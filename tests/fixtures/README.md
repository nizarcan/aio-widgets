# Fixtures

`usage-success.json` is a synthetic response matching the OpenCode Go usage
endpoint's schema. `aisk-usage-success.json` is a synthetic aisk `/usage`
response with healthy, expired-token, failed, limited, and null-usage accounts.
Neither contains real account identifiers or credentials. Widget tests use a
fixed clock, so the reset times remain deterministic regardless of the test date.
