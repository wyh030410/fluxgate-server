# Release log

Production changes, newest first. Field meanings and the commands that produce each value are in [RELEASE.md](RELEASE.md#1-record-the-release). Do not paste secrets, `.env` contents or customer data here.

Copy this block for each release:

```text
## YYYY-MM-DD HH:MM UTC — <one-line summary>
operator:        <name>
changed:         new-api | sub2api | nginx | web | installer
server commit:   <git rev-parse HEAD of the deployed checkout>
new-api:         NEW_API_IMAGE=<value or "default">  image id=sha256:<…>  /api/status version=<…>
sub2api:         SUB2API_IMAGE=<value or "default">  image id=sha256:<…>
agent:           Fluxgate-Setup-<version>-x64.exe  sha256=<…>  fluxgate_agent commit=<…>
contract:        tools/contract-check <pass|fail>; agent check-desktop-contract --ref <commit> <ok|fail>
db:              backup=<file on server or "none">  migrations/new tables=<…>
previous:        server commit=<…>  new-api image id=<…>  sub2api image id=<…>  installer=<…>
verification:    <which RELEASE.md section 2 checks passed>
notes:           <anything unusual; rollback performed? why?>
```

## Entries

### Pending cache-token evidence contract

Until gateway-measured input/cache usage is durably bound to the local task ID,
task-plugin token values and plugin "not applicable" declarations are exported
as v0 unknown evidence. One such terminal task makes the rolling seven-day
public cache-token statistic unavailable; availability returns only after that
hour leaves the complete 168-hour UTC window. This is a privacy and integrity
fail-closed behavior, not a billing change.

No entries yet. The first entry should record the state production is in now, read with the "Read what is running" commands in RELEASE.md, so the next release has a rollback target.
