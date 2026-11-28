-- Deactivate VESTIGE and WILL YOU CATCH ME? as print options. Existing orders are not affected.
update prints set active = false where artwork_id in ('vestige', 'will-you-catch-me');
