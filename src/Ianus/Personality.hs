-- Copyright (c) 2026, David Uhden Collado <david@uhden.dev>
--
-- This program is free software: you can redistribute it and/or modify
-- it under the terms of the GNU Affero General Public License
-- as published by the Free Software Foundation, version 3.
--
-- This program is distributed in the hope that it will be useful,
-- but WITHOUT ANY WARRANTY; without even the implied warranty of
-- MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
-- See the GNU Affero General Public License for more details.
--
-- You should have received a copy of the
-- GNU Affero General Public License along with this program.
-- If not, see <https://www.gnu.org/licenses/>.
{-# LANGUAGE OverloadedStrings #-}

module Ianus.Personality (
    PersonalityConfig (..),
    defaultPersonalityConfig,
    Mention (..),
    Personality,
    newPersonality,
    admitMention,
    expireMentions,
    choosePhrase,
    choosePhraseWith,
    phrases,
) where

import Control.Concurrent.STM (STM, TVar, atomically, modifyTVar', newTVarIO, readTVar, writeTVar)
import Control.Monad (unless)
import Data.ByteString qualified as B
import Data.Int (Int64)
import Data.Map.Strict qualified as M
import Data.Sequence (Seq, (|>))
import Data.Sequence qualified as Seq
import Data.Text (Text)
import Data.Word (Word64)
import Ianus.Brand (productName)
import System.IO (IOMode (ReadMode), withBinaryFile)

data PersonalityConfig = PersonalityConfig
    { personalityEnabled, groupMentions, directMentions :: !Bool
    , userCooldownSeconds, groupCooldownSeconds, groupWindowSeconds, groupMaxResponses :: !Int
    , globalWindowSeconds, globalMaxResponses, recentPhrases :: !Int
    }
    deriving (Eq)

defaultPersonalityConfig :: PersonalityConfig
defaultPersonalityConfig =
    PersonalityConfig
        { personalityEnabled = True
        , groupMentions = True
        , directMentions = False
        , userCooldownSeconds = 60
        , groupCooldownSeconds = 15
        , groupWindowSeconds = 600
        , groupMaxResponses = 10
        , globalWindowSeconds = 60
        , globalMaxResponses = 30
        , recentPhrases = 15
        }

-- IDs are local to the active account. Never correlate member profiles
-- across groups, even if they have the same visible name.
data Mention = GroupMention !Int64 !Int64 | DirectMention !Int64 deriving (Eq, Ord)

data Room = GroupRoom !Int64 | DirectRoom !Int64 deriving (Eq, Ord)

room :: Mention -> Room
room (GroupMention gid _) = GroupRoom gid
room (DirectMention cid) = DirectRoom cid

-- Last admitted time, group sliding window and recent catalog indices.
data History = History !Word64 !(Seq Word64) !(Seq Int)

data Budget = Budget !(Seq Word64) !(M.Map Mention Word64) !(M.Map Room History)

newtype Personality = Personality (TVar Budget)

newPersonality :: IO Personality
newPersonality = Personality <$> newTVarIO (Budget Seq.empty M.empty M.empty)

-- Fail closed under identity churn instead of evicting live cooldowns.
maxEntries :: Int
maxEntries = 4096

elapsed :: Int -> Word64 -> Word64 -> Bool
elapsed seconds now stamp = now >= stamp && now - stamp >= fromIntegral seconds * 1000000000

-- Call on the regular maintenance tick. Admission also checks the relevant
-- timestamps on every request, including at the exact expiration boundary.
expireMentions :: Personality -> PersonalityConfig -> Word64 -> STM ()
expireMentions (Personality state) cfg now = modifyTVar' state $ \(Budget global users rooms) ->
    Budget
        (Seq.dropWhileL (elapsed (globalWindowSeconds cfg) now) global)
        (M.filter (not . elapsed (userCooldownSeconds cfg) now) users)
        (M.mapMaybe prune rooms)
  where
    prune (History lastTime stamps recent)
        | elapsed 3600 now lastTime = Nothing
        | otherwise = Just $ History lastTime (Seq.dropWhileL (elapsed (groupWindowSeconds cfg) now) stamps) recent

-- Reserve before queueing, in the same transaction. A lost or failed
-- response consumes its reservation. No message bodies enter this state.
admitMention :: Personality -> PersonalityConfig -> Word64 -> Mention -> STM Bool
admitMention (Personality state) cfg now actor
    | not (personalityEnabled cfg && eligible) = pure False
    | otherwise = do
        Budget global users rooms <- readTVar state
        let live = Seq.dropWhileL (elapsed (globalWindowSeconds cfg) now) global
            target = room actor
            previous = M.lookup target rooms
            roomReady = case (actor, previous) of
                (_, Nothing) -> M.size rooms < maxEntries
                (DirectMention _, _) -> True
                (_, Just (History stamp _ _)) -> elapsed (groupCooldownSeconds cfg) now stamp
            userReady = maybe (M.size users < maxEntries) (elapsed (userCooldownSeconds cfg) now) (M.lookup actor users)
            (stamps, recent) = case previous of
                Nothing -> (Seq.empty, Seq.empty)
                Just (History _ times indices) -> (Seq.dropWhileL (elapsed (groupWindowSeconds cfg) now) times, indices)
            roomSlot = case actor of
                DirectMention _ -> Just Seq.empty
                GroupMention _ _
                    | Seq.length stamps < groupMaxResponses cfg -> Just (stamps |> now)
                    | otherwise -> Nothing
        case roomSlot of
            Just times | roomReady && userReady && Seq.length live < globalMaxResponses cfg -> do
                let history = History now times recent
                writeTVar state $! Budget (live |> now) (M.insert actor now users) (M.insert target history rooms)
                pure True
            _ -> pure False
  where
    eligible = case actor of
        GroupMention gid mid -> groupMentions cfg && gid > 0 && mid > 0
        DirectMention cid -> directMentions cfg && cid > 0

-- Obtain entropy only after admission. The bounded read closes its handle
-- before touching STM or the controller, including on an async exception.
choosePhrase :: Personality -> PersonalityConfig -> Mention -> IO Text
choosePhrase personality cfg actor = do
    bytes <- withBinaryFile "/dev/urandom" ReadMode (\h -> B.hGet h 8)
    unless (B.length bytes == 8) $ fail "No phrase entropy."
    let draw = B.foldl' (\acc b -> acc * 256 + fromIntegral b) 0 bytes
    atomically $ choosePhraseWith personality cfg actor draw

-- The caller has reserved a slot in this room. Keep selection and the
-- history update atomic so concurrent requests cannot choose the same line.
choosePhraseWith :: Personality -> PersonalityConfig -> Mention -> Word64 -> STM Text
choosePhraseWith (Personality state) cfg actor draw = do
    Budget global users rooms <- readTVar state
    let target = room actor
    case M.lookup target rooms of
        Nothing -> pure ""
        Just (History stamp times recent) -> do
            let candidates = [(i, line) | (i, line) <- zip [0 ..] phrases, i `notElem` recent]
                size = length candidates
                offset = fromIntegral (draw `mod` fromIntegral (max 1 size))
            case drop offset candidates of
                [] -> pure ""
                (index, line) : _ -> do
                    let next = Seq.take (recentPhrases cfg) (index Seq.<| recent)
                    writeTVar state $! Budget global users (M.insert target (History stamp times next) rooms)
                    pure $ "*" <> line <> "*\n\n— " <> productName

-- Original compositions in the voice of IANUS. Keep at least 100 distinct
-- entries and more than the maximum configured history length.
phrases :: [Text]
phrases =
    [ "Altera facie te excipio, altera te dimitto."
    , "Utrumque limen video, tu viam elige."
    , "Portam aperio, consilium tibi relinquo."
    , "Viam intranti monstro, exeunti lucem."
    , "Duo mihi sunt vultus, una fides."
    , "Ante me via patet, post me vestigia manent."
    , "Nec omne limen murum habet nec omnis domus fores."
    , "Quod oculis vidi, ore meo non prodo."
    , "Clavem tibi trado, non arbitrium tuum mihi vindico."
    , "Fores meas leniter pulsa, etiam susurrum audio."
    , "Hesterna memini, crastina exspecto."
    , "Primam lucem saluto, ultimam non retineo."
    , "Sol redit, dies idem non redit."
    , "Horas numero, sed nullam in arca servo."
    , "Vetus annus mihi terga dat, novus manum porrigit."
    , "In angusto limine duo saecula conveniunt."
    , "Unus gradus hodie te a vetere vita dividit."
    , "Quod mane pollicitus es, vespere recordare."
    , "Tempus tacitis quoque passibus incedit."
    , "Noctem claudo, aurora mihi succedit."
    , "Initia parva tueor, magna ex iis oriuntur."
    , "Primum gradum committe terrae, secundum prudentiae."
    , "Saepe ad finem viae primum te ipsum invenis."
    , "Semen in tenebris incipit, in luce floret."
    , "Finis operis iudicii mei initium est."
    , "Ad novam portam veterem iram depone."
    , "Redeunti quoque patet initium."
    , "Eadem ianua et valedicenti et redeunti servit."
    , "Res novas antiqua mente perpendo."
    , "Vix unam viam claudo, cum altera apparet."
    , "Quae mihi credis, etiam a curiosis diis celo."
    , "Fidem pro clave accipio."
    , "Inter duas facies meas secretum tuum quiescit."
    , "Nomina transeuntium in lapide non incido."
    , "Cui clavem dederis, semper memento."
    , "Magis mihi placet fides probata quam promissa."
    , "Qui domum tuam novit, nondum hospes tuus est."
    , "Ad fores nomen audio, in limine mores specto."
    , "Non quaero quid sub pallio feras."
    , "Quod sub sigillo accepi, sub sigillo relinquo."
    , "In silentio cardinum consilium meum audies."
    , "Etiam tacens ianuam custodio."
    , "Quod dicere licet, tacere interdum praestat."
    , "Duobus vultibus video, uno ore parce loquor."
    , "Verbum semel emissum nulla sera continet."
    , "Cum omnes clamant, ego vestigia ausculto."
    , "Audi prius quam respondeas, considera prius quam aperias."
    , "Silentio tuo locum apud me servo."
    , "Tacita nox plurima mihi narrat."
    , "Saepe clauso ore viam paci aperio."
    , "Liber est qui etiam abire potest."
    , "Nullam ianuam ita aperio ut te intrare cogam."
    , "Libertati tuae limen praebeo, vincula recuso."
    , "Clavis in aliena manu libertatem tuam non tuetur."
    , "Mihi fores parent, mihi voluntas tua non paret."
    , "Dignus est libertate qui alienae libertati parcit."
    , "Qui exire vetat, hospitium in carcerem mutat."
    , "Nemo me iubente amicus fit."
    , "Etiam invito hospiti exitum monstro."
    , "Sua cuique via, commune omnibus caelum."
    , "Oculos in utramque partem verto, ne quid temere agam."
    , "Non bis pulsanti statim bis aperio."
    , "Prius cardines experior quam pondus portae commoveo."
    , "Aspice quo ducat via, non quam lata sit."
    , "Noli clavem perdere dum aurum eius miraris."
    , "Ante noctem seram proba."
    , "Qui vestigia legit, saepe insidias vitat."
    , "Etiam inter amicos vigilare possum sine metu."
    , "Prudentia mea dubitationi tempus concedit."
    , "Quod facile aperitur, difficile interdum clauditur."
    , "Fortuna fores meas sine nuntio pulsat."
    , "Felicem voco qui domum redire gaudet."
    , "Ventum mutare nequeo, portam adversus ventum claudo."
    , "Fortuna clavem offert, usum clavis sapientia docet."
    , "Eadem pluvia alium fugat, alium recreat."
    , "Multas vias video, unam tantum pedibus teris."
    , "Non omne quod sero venit frustra venit."
    , "Fata per angustas quoque rimas intrant."
    , "Fortunam in limine saluto, intus labori confido."
    , "Spem admitto, superbiam foris relinquo."
    , "Ad me dives et pauper eodem passu accedunt."
    , "Hospitis animum melius in discessu cognosco."
    , "Alii urbem intrant, alii se ipsos fugiunt."
    , "Faciem mutare facile est, animum emendare difficile."
    , "Ego duos vultus habeo, homines saepe plures."
    , "Qui nimis festinat, limen ipsum non videt."
    , "Ira fores impellit, patientia clavem invenit."
    , "Pauca secum fert qui sine timore proficiscitur."
    , "Qui omnes suspicatur, solus in limine senescit."
    , "Non vestem, sed animum hospitis aestimo."
    , "Inter umbram et lucem sedem mihi delegi."
    , "Sidera supra fores meas sine strepitu transeunt."
    , "Dum tu dormis, ego duas vias observo."
    , "Nox alterum vultum meum velat, alterum luna illuminat."
    , "Sub una porta mille itinera latent."
    , "Aqua limen non quaerit, viam tamen invenit."
    , "Per rimam portae caelum interdum conspicio."
    , "Clavis mea parva est, magna tamen movet."
    , "Ubi via oculis tuis finitur, ibi alter meus vultus vigilat."
    , "Limen meum inter memoriam et spem stat."
    , "Discedenti viatori partem lucis meae do."
    , "Nec umbra praeteriti nec metus futuri te teneat."
    , "Adhuc in limine es, adhuc eligere potes."
    , "Dum fores claudo, bonam tibi noctem precor."
    ]
