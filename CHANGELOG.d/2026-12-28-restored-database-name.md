### Infrastructure: a restored database can take over (#637)
- A database that comes back from a backup keeps a new name, but the hosting code knew only one fixed name. The address
  list, the migration task, the alarms and the daily backups would all have stayed with the old database.
  `db_restored_as` names the restored one.
- `up.sh` refuses a plan that renames, replaces or deletes the live database.
- `production-secrets.sh --database-url` writes only the database's address again. Until now the only way also replaced
  the vault key, and everything families had sealed would have been lost.
- The README has the steps in their order. Nothing is applied.
