# Nanoleaf Shapes follows your Windows PC

Turn your Nanoleaf lights **on when your Windows 11 PC starts (or you sign in)** and **off when it shuts down or restarts**, using Nanoleaf's local OpenAPI. No cloud, no extra software, just PowerShell and Task Scheduler.

It also includes a small menu so you can check that your API token is still valid, test the lights, get a new token, and read a detailed log, without remembering any commands.

> Written for **Nanoleaf Shapes**. Other Nanoleaf models that expose the local OpenAPI on port 16021 (Light Panels, Canvas, Elements, and similar) should work the same way, but only Shapes was targeted. Models that don't support this API (for example, some Essentials products) won't work.

## Why this exists

The Nanoleaf Desktop app has schedules, but nothing that ties your lights to your computer being on or off. This fills that gap.

## What you get

- **Lights on** at startup and at sign-in, with retries for up to about a minute while the network comes up.
- **Lights off** at shutdown and restart.
- **Token health check** (`Check token`): tells you if the saved token is valid, rejected, or the controller is unreachable, and says exactly what to do next.
- **Control test**: flips the lights, confirms the change by reading the state back, then restores them.
- **New token in one step**: put the controller in pairing mode and pick a menu option.
- **Log file** with every request sent, every response received (status, timing, body), and a run ID to trace one run from start to end. Your token is never written in full.
- **Menu** (`NanoleafControl.bat`) so day-to-day use needs no command line.

## Requirements

- Windows 10 or 11 with Windows PowerShell 5.1 (built in)
- A Nanoleaf with the local API reachable from your PC
- The Nanoleaf controller's **IP address** (see [Finding your Nanoleaf](#finding-your-nanoleaf))
- Administrator permission **once**, to install or uninstall

## Quick start

1. Put `NanoleafControl.bat` and `NanoleafOff.ps1` in the same folder.
2. Double-click **`NanoleafControl.bat`**.
3. Choose **3  Install or update**, enter the controller's IP address, and click **Yes** on the Windows permission prompt.
4. When asked, hold the controller's **power button for 5 to 7 seconds** until the LED flashes, then press Enter. You have about 30 seconds to finish pairing.
5. Choose **1  Check token and test the lights**. You should see the lights flip and return.

That's it. Restart your PC and the lights should go off at shutdown and come back on at startup.

### The menu

```
 1  Check token and test the lights
 2  Get a new token
 3  Install or update (asks for administrator permission)
 4  Turn lights on now
 5  Turn lights off now
 6  View log
 7  Uninstall (asks for administrator permission)
 8  Check automation status (asks for administrator permission)
 Q  Quit
```

The top of the menu shows your device IP, the last four characters of your token, whether the automation is installed, and the time of the last automatic run.

## Command line

Everything in the menu is also available as switches. Only `-Install` and `-Uninstall` need an Administrator window.

```powershell
powershell -ExecutionPolicy Bypass -File .\NanoleafOff.ps1 -Install -Ip 192.168.1.50
powershell -ExecutionPolicy Bypass -File .\NanoleafOff.ps1 -Test
powershell -ExecutionPolicy Bypass -File .\NanoleafOff.ps1 -NewToken
powershell -ExecutionPolicy Bypass -File .\NanoleafOff.ps1 -On
powershell -ExecutionPolicy Bypass -File .\NanoleafOff.ps1            # lights off
powershell -ExecutionPolicy Bypass -File .\NanoleafOff.ps1 -CheckTasks
powershell -ExecutionPolicy Bypass -File .\NanoleafOff.ps1 -Uninstall
```

| Switch | What it does |
|---|---|
| `-Install -Ip <ip>` | Pairs (or reuses a still-valid token), copies the script to `C:\Program Files\NanoleafOff`, and creates two scheduled tasks |
| `-Test` | Checks the token, then flips the lights, confirms, and restores them |
| `-NewToken [-Ip <ip>]` | Gets and saves a new token. The controller must be in pairing mode |
| `-On` / no switch | Turns the lights on / off |
| `-CheckTasks` | Shows the scheduled tasks' state, last run time and result (run as Administrator) |
| `-Menu` | Shows the menu |
| `-Uninstall` | Removes the tasks and the installed script (the log and settings folder is kept) |

### Exit codes (`-Test`)

| Code | Meaning |
|---|---|
| 0 | Token valid and control test passed |
| 2 | Token rejected by the controller |
| 3 | Controller unreachable |
| 4 | Token valid, but the control test failed |

Other modes use 0 for success, 1 for failure, and 2 when the token is rejected.

## How it works

`-Install` creates two tasks that run as `NT AUTHORITY\LOCAL SERVICE`, so they work even when nobody is signed in:

| Task | Trigger | Action |
|---|---|---|
| Nanoleaf On at Startup | At startup and at sign-in | `NanoleafOff.ps1 -On` |
| Nanoleaf Off on Shutdown | System log event 1074 (shutdown or restart started) | `NanoleafOff.ps1` |

Sign-in is included because with Windows **Fast Startup** a "shutdown" is partly a hibernate, so the startup trigger may not fire on the next boot.

The script talks to the controller's local API on port 16021:

- `POST /api/v1/new` to get a token (pairing mode only)
- `GET /api/v1/<token>/` to check the token
- `GET /api/v1/<token>/state/on` to read power state
- `PUT /api/v1/<token>/state` with `{"on":{"value":true|false}}` to switch the lights

See the official [Nanoleaf OpenAPI documentation](https://nanoleaf.atlassian.net/wiki/spaces/nlapid/pages/2789310530/Nanoleaf+Light+Panels+Open+API+Documentation) and [Quick Start Guide](https://support.nanoleaf.me/hc/en-us/articles/41105798500628-API-Quick-Start-Guide).

## Where things are stored

| What | Where | Who can change it |
|---|---|---|
| Script used by the tasks | `C:\Program Files\NanoleafOff\NanoleafOff.ps1` | Administrators only |
| Settings (IP and token) | `C:\ProgramData\NanoleafOff\config.json` | Any user on the PC |
| Log | `C:\ProgramData\NanoleafOff\nanoleaf.log` (rotated at 1 MB to `.log.old`) | Any user on the PC |

The settings folder is writable by normal users so that checking and renewing the token needs no administrator prompt. The script that actually runs as `LOCAL SERVICE` stays in Program Files, where only administrators can edit it.

### Reading the log

Each line has a timestamp, a level, a run ID in brackets and a message. All lines from one run share the run ID.

```
2026-12-03 21:09:00.120  TRACE  [3fa91c20]  RUN START mode=TurnOn version=4 script=C:\Program Files\NanoleafOff\NanoleafOff.ps1 user=NT AUTHORITY\LOCAL SERVICE ...
2026-12-03 21:09:00.180  TRACE  [3fa91c20]  REQUEST  PUT http://192.168.1.50:16021/api/v1/****a1b2/state body={"on":{"value":true}} (timeout 2s)
2026-12-03 21:09:00.260  TRACE  [3fa91c20]  RESPONSE 204 in 78 ms, body=(empty)
2026-12-03 21:09:00.262  INFO   [3fa91c20]  Lights turned on.
2026-12-03 21:09:00.263  TRACE  [3fa91c20]  RUN END exit code 0
```

Runs started by the scheduled tasks show `user=NT AUTHORITY\LOCAL SERVICE`, which is how you can tell the automation really ran.

## Finding your Nanoleaf

- Check your router's device list for a name containing "Nanoleaf" or the model name. Reserve that address in your router so it doesn't change.
- Or test a candidate address from PowerShell. `TcpTestSucceeded : True` on port 16021 is a strong sign:

  ```powershell
  Test-NetConnection 192.168.1.50 -Port 16021
  ```

- Nanoleaf Shapes connects over **2.4 GHz** Wi-Fi. Your PC can stay on 5 GHz as long as both are on the same local network.

## Troubleshooting

**The menu says "not installed", or the task isn't found.**
Windows hides tasks that run as `LOCAL SERVICE` from normal users. Choose menu option **8** (asks for administrator permission) to see the real state, or open Task Scheduler as administrator and look in the main *Task Scheduler Library* folder. The menu also shows the last automatic run time, read from the log.

**"The Nanoleaf rejected the saved token."**
The token was revoked or the controller was reset. Put the controller in pairing mode (hold the power button 5 to 7 seconds until the LED flashes) and choose menu option 2, within about 30 seconds.

**"Not in pairing mode" when getting a new token.**
Pairing mode times out after roughly 30 seconds. Hold the button again and retry right away.

**"Could not reach the Nanoleaf."**
- Check the lights are powered and the IP address is right.
- Run `Test-NetConnection <ip> -Port 16021`.
- Make sure your PC and the controller are on the same network, not a guest network.
- Turn off **AP or client isolation** on your router for your main network.
- If your PC and the controller have addresses on different ranges (for example `192.168.0.x` and `192.168.1.x`), they may be behind different routers. Your own router plugged into your provider's router often causes this.
- If the address changed, run `-NewToken -Ip <new IP>`.

**Lights don't turn off at shutdown every time.**
Windows doesn't wait for a scheduled task to finish before it stops processes, so the request can occasionally be cut off. If you have Windows 11 **Pro**, a shutdown script is more dependable, because Windows waits for it:

1. Run `-Install`, then disable the "Nanoleaf Off on Shutdown" task in Task Scheduler.
2. Open `gpedit.msc` and go to *Computer Configuration, Windows Settings, Scripts (Startup/Shutdown), Shutdown, PowerShell Scripts*.
3. Add `C:\Program Files\NanoleafOff\NanoleafOff.ps1`.
4. Turn off Fast Startup, which can stop shutdown scripts running reliably.

**Lights don't come on after waking from sleep.**
That isn't covered. The startup and sign-in tasks don't fire on resume, and going to sleep doesn't turn the lights off.

**Nothing happens when I run the script.**
You may be running a different copy from the one the tasks use. The script warns when the file you run differs from the installed one. Choose **3** to update the installed copy, then read the log (menu option 6).

**PowerShell says the script is blocked or not digitally signed.**
Run it with `-ExecutionPolicy Bypass` as shown above (the `.bat` file does this for you). If the file came from a download, right-click it, choose Properties, and tick *Unblock*.

## Limitations

- Restarts also turn the lights off, then back on at startup (the shutdown trigger can't tell a restart from a shutdown).
- Sleep, hibernate and power loss are not handled.
- The API uses plain HTTP on your local network, and the token lives in a file any user on the PC can read. Treat the token like a local password and don't use this on a shared or untrusted network.
- Signing in turns the lights on again, even if you switched them off by hand.

## Uninstall

Choose menu option **7**, or run `-Uninstall` as Administrator. The tasks and the installed script are removed. The folder `C:\ProgramData\NanoleafOff` (settings and log) is kept, so delete it yourself if you want everything gone. You can also remove the token from the Nanoleaf side by resetting pairing in the Nanoleaf app or on the controller.

## Contributing

Issues and pull requests are welcome, especially reports of other Nanoleaf models that do or don't work.

## License

MIT License

Copyright (c) [2026]

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
## Disclaimer

This is an unofficial project and is not affiliated with or endorsed by Nanoleaf. Use at your own risk.
