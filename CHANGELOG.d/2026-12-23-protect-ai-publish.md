### Security — publishing the AI image needs the strictest review (#1963)
- A change to `ai-engine-publish.yml`, or to the scripts that check a production release before it runs, now counts as
  risk R3: two different signers, one of them the security key. Until now a change to only these files counted as R2.
- The same rule now covers the child app's publish hold and its build workflow, the AI release records, and the two
  engine files that refuse an unapproved or changed model.
