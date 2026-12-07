-- #1435: add default ON sms monitoring for existing children without overwriting explicit choices.
UPDATE "RuleSet"
SET "socialMonitoring" = "socialMonitoring" || '{"sms": true}'::jsonb
WHERE NOT ("socialMonitoring" ? 'sms');
