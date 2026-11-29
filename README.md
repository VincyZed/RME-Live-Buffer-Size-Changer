# RME WDM Reset

A one-command Windows tool for the RME Fireface UCX (USB driver) that repairs WDM audio after an ASIO buffer-size change.

You pick a buffer size in a terminal menu. The tool applies it, forces a sample-rate change that makes RME tear down and rebuild its WDM devices, and gets out of the way. It is designed to be bound to a hotkey (for example, an OpenHotKey script) so the whole repair takes one keystroke.

## The problem

The Fireface UCX can be used through two driver stacks at the same time:

- **ASIO** for a DAW such as FL Studio.
- **WDM** for everything else: a browser, YouTube, Discord, system sounds, etc.

RME treats a buffer-size change on the ASIO side as a device reset. If a WDM client is streaming while that reset happens, the reset cannot complete cleanly. The result is that ASIO audio keeps working but WDM audio silently dies until the WDM devices are rebuilt.

The manual repair is awkward: close ASIO applications except FL Studio, enable Auto Close in FL so it lets go of the driver, open RME Fireface USB Settings, change the buffer size, change the sample rate away and back, click OK, then disable Auto Close again. Every step has to happen in the right order.

## Why this tool exists

- RME documents that changing the ASIO buffer size performs a device reset, which fails when WDM clients are active.
- RME documents that changing the sample rate removes and re-adds all WDM devices. That is the only driver-level action known to reliably force the rebuild.
- There is no documented RME CLI, driver ioctl, or public Windows API for a gentle reset that keeps active WASAPI clients alive.
- The RME control panel ignores synthetic Win32 combo-box notifications (`CB_SETCURSEL` + `WM_COMMAND`). Earlier versions of this tool appeared to work but never actually changed the driver setting. Real mouse clicks and real arrow-key/Enter input are required.
- The flow is deterministic and short enough to automate once, instead of repeating a fragile manual sequence.

## What it does

1. Opens a terminal window with a menu of the buffer sizes the driver actually offers.
2. Terminates **all** `digicheck.exe` processes (DigiCheck holds the ASIO driver).
3. Opens or reuses **Fireface USB Settings** and waits until the sample-rate and buffer fields become editable. Opening this window also removes focus from FL Studio, which is what triggers Auto Close.
4. Applies the selected buffer size.
5. Steps the sample rate up by one offered value and clicks **OK once**. RME tears down and rebuilds its WDM devices on that change.
6. Reopens the same DigiCheck instances that were running, from the same executable paths.
7. Closes the console on success. On failure it leaves the console open so the error can be read.

The source contains a comment explaining the single rate step: FL Studio reclaims the ASIO driver when the settings dialog closes and is expected to restore its own project rate, so switching the rate back manually is unnecessary.

> **Observed caveat:** in local testing FL Studio did *not* put the rate back, and the driver stayed at the stepped-up value. See [Troubleshooting](#troubleshooting).

## Requirements

- Windows with the RME Fireface USB driver installed (tested against the driver dated 2026-11-06).
- The RME control panel at `C:\Program Files\RME\Fireface\firefaceusb_x64.exe`.
- Windows PowerShell 5.1 or later (`powershell.exe`). The script uses `UIAutomationClient`, `UIAutomationTypes`, `System.Windows.Forms`, and `System.Drawing`.
- FL Studio with **Auto Close** enabled while the tool runs.
- No other ASIO client holding the driver.

## Install and use

Copy the three files in this folder anywhere, then either double-click `Reset Rme Wdm.cmd` or point your hotkey launcher at it.

Recommended FL Studio workflow:

1. Open FL Studio audio settings and enable **Auto Close**.
2. Run `Reset Rme Wdm.cmd` (or press your hotkey).
3. A terminal appears with the buffer-size menu. Press a number key, or use Up/Down and Enter. Press Esc to cancel.
4. The tool does the rest. The console closes when it finishes.
5. Disable Auto Close in FL Studio afterward if you want it off.

Buffer sizes offered by the tested driver: 48, 64, 96, 128, 256, 512, 1024, 2048 samples. The menu is built from the live control, so other driver versions show their own values.

## Commands

| Command | Purpose |
| --- | --- |
| `Reset Rme Wdm.cmd` | Interactive configure flow; the intended entry point. |
| `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\RmeWdmReset.ps1 -Action Configure` | Same flow without the .cmd wrapper. |
| `... -Action Configure -BufferSize 256` | Skip the menu and apply a known size. |
| `... -Action Probe` | Read-only dump of the current sample rate, buffer size, WDM count, and whether the fields are editable. |
| `... -Action Ui` | Small WinForms button that runs the sample-rate reset without the buffer menu. |
| `... -Action SetRate -Rate 44100` | Recovery tool that sets one exact sample rate. |

Switches:

- `-DelayMs` - optional extra wait after clicking OK; defaults to 0.
- `-KeepOpen` - for `-Action Probe` only; leaves the RME dialog open.
- `-NoLaunch` - fail instead of opening the RME control panel automatically.

## How it works

- Finds the **Fireface USB Settings** dialog through UI Automation, then locates combos by control ID: sample rate `1576`, buffer size `1536`, WDM devices `1566` on this driver version.
- Enumerates combo items with `CB_GETCOUNT`, `CB_GETCURSEL`, and `CB_GETLBTEXT` Win32 messages.
- Opens the dropdown using the control's style: the sample-rate combo is editable and needs a click on its arrow; the buffer-size combo is a dropdown list and responds to `CB_SHOWDROPDOWN`. Arrow keys change the highlighted item and Enter accepts it.
- Clicks the dialog's OK button (`BM_CLICK` on control ID 1) as the final commit. Nothing is applied before that; if an error occurs earlier, the dialog is cancelled.
- Reacquires combos after the buffer change, because RME recreates the controls and cached handles go stale.
- Keeps waits to the minimum needed for the UI to process input: there is no fixed sleep after the change. The only waits are for the settings window to appear after launch, for the dropdown to open, and for ASIO to be released.

Sample-rate selection is deliberately one step upward, wrapping to the lowest rate at the top of the list:

```powershell
# FL Studio reclaims the ASIO driver when the settings dialog closes and
# restores its own project rate. One committed upward change is enough: it
# rebuilds the WDM devices, and FL puts the original rate back. Do not
# switch the rate back here, and do not wait for a second change.
```

## Safety and limitations

- The script force-kills every `digicheck.exe` process and restarts the same number of instances from the same executable paths afterward. Unsaved DigiCheck state is not preserved.
- If the sample-rate or buffer-size field is greyed out, the script stops with an error. FL Studio must have Auto Close enabled and no other ASIO app may hold the driver.
- It does not close FL Studio or other ASIO applications for you.
- If the DAW does not restore its rate, the driver stays at the stepped-up value. Running the tool again steps it up again, wrapping at the top of the list. Use `-Action SetRate -Rate 44100` to set an exact rate when ASIO is released.
- Control IDs and dialog layout are driver-specific. If RME changes them, use `-Action Probe` to inspect the dialog.
- The tool automates a visible desktop session. It cannot work in a non-interactive session or with redirected console input.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| `Sample Rate is greyed out` | Enable Auto Close in FL Studio, close other ASIO apps, and retry. |
| `Fireface USB Settings did not close after the sample-rate change` | Click OK manually if the dialog is still open, then retry. |
| Menu does not accept number keys | Run the `.cmd` from Explorer or a normal terminal; redirected stdin cannot be read. |
| WDM audio still dead | Confirm the WDM playback device is selected in Windows sound settings, and check that the rate change was actually committed with `-Action Probe`. |
| Driver rate stays high after a run | Your DAW did not restore it. Use `-Action SetRate -Rate <your rate>` with ASIO released. |

## Files

- `RmeWdmReset.ps1` - the complete tool.
- `Reset Rme Wdm.cmd` - hotkey/double-click entry point.
- `README.md` - this document.
