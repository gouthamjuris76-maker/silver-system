# Code Secure Escrow – Verification Toolkit v1.0

Tools for the annual **Production Match & Build Verification** (first client: Sumeru / Audit360).

| File | What it does | Who runs it |
|---|---|---|
| `csv_fingerprint.sh` | Read-only. SHA-256 fingerprint of every deployed application file, plus runtime versions. Skips logs, tmp, installed libraries and secrets (`master.key`, `.env`). | Vendor, on each production server, on a recorded session witnessed by CSE |
| `csv_compare.py` | Compares a production manifest with the escrow manifest. FAIL if a deployed file is missing from escrow or differs. Agreed environment-specific files are reported, not failed. | CSE |
| `build_verify_rails.sh` | Rebuilds a Rails app from the deposit alone, with no network: offline gem install, PostgreSQL schema load, zeitwerk check, asset compile, Sidekiq/Redis, boot + `/up`, test suite. | CSE, in the isolated AWS build environment |

## Production match
```bash
# on the production server (vendor runs, CSE witnesses)
./csv_fingerprint.sh -c audit360-web-rails -d /path/to/deployed/app -o /tmp
# on the escrow deposit (CSE)
./csv_fingerprint.sh -c audit360-web-rails -d /path/to/deposit -o /tmp
# compare
python3 csv_compare.py --production prod.txt --reference escrow.txt --exceptions agreed.txt --report match-report.txt
```

## Build verification (must run with no network)
```bash
unshare -n bash -c 'build_verify_rails.sh /path/to/deposit report.txt'     # Linux test box
# AWS: build host in a private subnet with no internet gateway / NAT
```
Vendor deposit must include `.ruby-version`, `Gemfile.lock` and `vendor/cache` (`bundle cache --all`).

## Tested on 9 Dec 2026
Sample Rails 7.1.6 app (Ruby 3.3.6, Bundler 2.5.22, Sidekiq 6.0.4, PostgreSQL 16, Redis), network removed:
- Build: **PASS 11/11** in about 1 minute → `trial-run-2026-12-09/build-report-PASS.txt`
- Control (one gem removed): **FAIL**, "Could not find sidekiq-6.0.4 in cached gems" → `build-report-control-missing-gem-FAIL.txt`
- Production match: identical → MATCH; un-escrowed hotfix + modified file → MISMATCH with both listed; secrets not fingerprinted.

Not yet built: runners for Angular, .NET, Python and Ionic/Android (procedures are in the test plan; to be built and proven on Audit360 during the dry run).
