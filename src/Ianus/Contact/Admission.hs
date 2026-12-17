{-# LANGUAGE OverloadedStrings #-}

-- Keep enumeration, capacity checks and mutation guards on the same
-- definitions. The first parameter of each fragment is the active user ID.
module Ianus.Contact.Admission (activeFrom, issuedFrom, pendingFrom) where

import Ianus.Database (Query)

-- APIAddContact creates a direct connection before a contact exists. Count
-- its outstanding slot across restarts and release it when the same
-- connection is attached to a contact or deleted by the controller.
issuedFrom :: Query
issuedFrom =
    " FROM connections WHERE user_id=? AND conn_type='contact' AND contact_id IS NULL \
    \ AND conn_level=0 AND via_contact IS NULL AND contact_conn_initiated=1 AND conn_req_inv IS NOT NULL"

-- Upstream getUserContacts loads full profiles and images before filtering
-- provisional contacts. Only project the two public administration fields.
activeFrom :: Query
activeFrom =
    " FROM contacts ct WHERE ct.user_id=? AND ct.deleted=0 AND EXISTS \
    \ (SELECT 1 FROM connections c WHERE c.user_id=ct.user_id AND c.contact_id=ct.contact_id)"

-- The pinned chat store creates a provisional contact for an inbound request.
-- Accepted requests can remain in contact_requests; a connection distinguishes
-- them. Scope admission to the current address (never approve revoked links).
pendingFrom :: Query
pendingFrom =
    " FROM contact_requests r JOIN user_contact_links u ON u.user_contact_link_id=r.user_contact_link_id \
    \ WHERE u.user_id=r.user_id AND r.user_id=? AND u.local_display_name='' AND u.group_id IS NULL \
    \ AND r.business_group_id IS NULL AND NOT EXISTS \
    \ (SELECT 1 FROM connections c WHERE c.user_id=r.user_id AND c.contact_id=r.contact_id)"
