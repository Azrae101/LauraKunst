-- Deactivate VESTIGE as a print option. Existing orders are not affected.
update prints set active = false where artwork_id = 'vestige';
