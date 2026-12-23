# RafiBoot 3.0 preview

This branch is for testing on Wi-Fi. Use install3.sh. The legacy install.sh is a v2 packaging fixture and can replace the stable launcher. The preview stores a checksum-verified archive in Documents/.siboot/v3 and publishes Documents/bin/rafiboot3 atomically.

```sh
curl -fsSL https://raw.githubusercontent.com/Rafi918/rafisign/rafiboot-v3/ashell/install3.sh | sh
```

The last step runs public connectivity checks. A failed probe returns a nonzero exit even if the launcher was installed. The public checks do not authenticate. The app, account, pairing, settings and signing history remain shared. Run only one engine at a time. Stop the UI with quit before maintenance. Use rafiboot for the stable engine. This switches code only and does not undo account changes or installed profiles.

| Command | Effect |
|---|---|
| rafiboot3 wifi | Public Apple URL bag, developer endpoint reachability and selected or first candidate V3 metadata |
| rafiboot3 check-session | Contacts Apple using the saved session and checks the saved team without committing credentials or registering a device. May request a signing token. |
| rafiboot3 | Installer UI, including explicit Apple reconnect |
| rafiboot3 status | Local report, no Apple requests |
| rafiboot3 renew | Renew matching apps and verify on device |
| rafiboot3 daily | Also attempt safe repair of missing IDs, which consumes quota |
| rafiboot3 shortcut | Daily renewal plus a request to run RafiDone |

A successful refresh requires matching profile readback. A callback request cannot confirm VPN shutdown. The OS may suspend a locked device. Do not enable two daily automations. The preview is based on the existing signing and pairing libraries. An Apple timeout during a POST is an unknown outcome and must not trigger automatic replay or logout.

## Shareable report

Run the following in a-Shell with the installer UI closed.

```sh
rafiboot3 report
```

The report replaces Documents/RafiBoot-report.txt. It checks the public endpoints first. If they pass, it attempts a saved-session check and team lookup without committing new credentials. No apps are renewed. A failure returns nonzero and still writes the report. An INCOMPLETE file means the process did not finish. The file contains timestamps, runtime version, built-in server names, state flags, renewal counts, stage labels and HTTP outcomes. It excludes raw logs, custom host names, URLs, IDs, addresses and credentials. Share only that file after review.

### Optional alternate route check

```sh
rafiboot3 report-iloader
```

This chooses ani.iloader.app for one diagnostic only. The public probe validates the WebSocket upgrade and greeting, then closes without supplying an identifier. If the public checks pass, the saved-session check uses the alternate server's own local Anisette identity and requests credentials only from Apple. It does not store the result or change server selection. The ordinary report uses the configured route.

Run `rafiboot3 routes` or `sh install3.sh routes` to compare mac-ani and
iloader public V3 metadata and the initial WebSocket greeting in parallel.
The probe stops before sending an identifier. It does not access the account,
change the selected server, or test Apple login. Both checks must pass for
exit code zero. See Documents/RafiBoot-routes.txt even on partial failure.

### Saved-session recovery (3.0.7)

Use `rafiboot3 recover` or `sh install3.sh recover` with the UI closed. Unlike
`report`, recovery may save a refreshed signing session. It pins the original
built-in provider and requires the corresponding saved provisioning record. It never requests
a password, registers a device or renews apps. It checks the saved team's ID
before accepting a token and makes at most one app-token request. See
Documents/RafiBoot-recovery.txt. A failed verification leaves the saved account
in place. Anisette -45061 triggers at most one reprovision per header request
using the existing provider-specific keychain identifier. This does not guarantee
the provider will accept the old identifier or Apple will accept the session.

### Python-only installation for a-Shell

If WebAssembly is unavailable, download the self-contained Python zipapp.
Run each line separately. The package includes the same engine as install3.sh.

```sh
curl -fSL https://raw.githubusercontent.com/Rafi918/rafisign/rafiboot-v3/ashell/bin/boot3.pyz -o boot3.pyz
python3 boot3.pyz
```

For an explicit one-time recovery, use `python3 boot3.pyz recover` as the second
line. Installation alone does not contact Apple. The package checks the inner
archive against its included digest. Only download from a trusted GitHub URL.

[إعداد التجديد التلقائي على الآيفون](DAILY-AR.md)

In 3.0.8, daily and shortcut use the saved provider and existing signing
certificate. They verify matching installed profiles before repairing a missing
identifier. They leave embedded SideStore preferences unchanged, and use the
current token for handover. Use `rafiboot3 today` for a local same-day summary.

### 3.0.11 · unattended checks

- `rafiboot3 shortcut` uses device readback. It skips profile renewal above
  five days remaining. The session and certificate are still checked.
  `daily` forces profile refresh. `renew` retains the manual verbose flow.
- `rafiboot3 dashboard` and My apps show the last attempt. `history` shows
  30 attempts including local app names and expiry when known. The callback
  contains counts and dates only. `alert` prints nothing on a healthy day.
- `rafiboot3 receipt` reads the installed SideStore receipt over LocalDevVPN.
  It can confirm a specific new delivery if the guest recorded the matching
  run, account link and team. It cannot prove current Apple session validity.
- `rafiboot3 update` uses the most recent successful preview push, validates
  the digest at its commit, then switches the preview launcher. `rollback`
  restores the phone-tested 3.0.10 baseline, not user data or installed apps.
  Reinstall the .pyz to regain these commands. CI checks the authentication
  modules against session-baseline.sha256 before accepting release builds.
