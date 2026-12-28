# How to run

**Phone:** tap the APK link in [README.md](README.md). Later updates appear inside the app.

## Copy screenshots to the laptop

Needs Node 20 or newer and Git for Windows. In this folder:

```powershell
node desktop/server.mjs
```

It prints an address and a code. On the phone, open **Laptop**, type both, tap **Connect**, then **Copy to laptop**. The code is needed only the first time. Phone and laptop must be on the same Wi-Fi. If Windows asks about the firewall, allow private networks.

Pictures go to `Pictures\Screenshot Triage`. It stops when the drive has under 2 GB free. To use another drive:

```powershell
node desktop/server.mjs --out "D:\Screenshot Triage"
```

| File there | What it is |
|---|---|
| `Keep\2026-12\` | Your pictures, by month |
| `Opportunities.csv` | Deadlines, links and warnings. Opens in Excel |
| `catalog.json` | Every file by its hash, where each copy is, and when it was last checked. For the multi-device file ledger |
| `history.jsonl` | What was copied and what went to the phone's bin |

If campus Wi-Fi blocks devices from seeing each other, use the phone's hotspot.

If `social-link-aggregator` sits beside this folder and has been run, its links appear under **Closing soon** on the phone.

## Tests

```powershell
node --test desktop/server.test.mjs
```

Expected: `pass 13`, `fail 0`. The app's own tests run on GitHub for every branch. See [docs/handoff/START-HERE.md](docs/handoff/START-HERE.md).
