# RME Live Buffer Size Changer

A one-command Windows tool for USB RME audio interfaces that repairs WDM audio after an ASIO buffer-size change while a DAW is opened. Designed to be bound to a hotkey (for example, AutoHotKey).
This tool has been written for my personal use and provided as-is.

## Why this tool exists

On Windows, RME audio interfaces can be used through two driver stacks at the same time:

- **ASIO** for DAWs and some other specialized audio applications, such as RME's own DigiCheck NG (more on that later)
- **WDM** for everything else: browsers, YouTube, Discord, system sounds, etc.

Because of the way the RME drivers are built, buffer-size changes on the ASIO side do not result in a device/driver reset. This means that if WDM client are active while a buffer size change happens, either the ASIO application, or most likely WDM client applications will suffer from playback and buffer mismatch issues.

### Manual workaround

In FL Studio, there is a sequence of steps that can be done to get around this problem while not needing to restart the DAW or reload a project:
1. Close other applications that use the ASIO driver (in my case, I usually have DigiCheck NG opened while in FL)
2. Open FL's audio settings and enable "Auto Close" so it lets go of the ASIO driver when unfocused. At this point, there should be no remaining process binded to the ASIO driver.
3. Open the RME ASIO driver settings
4. Set the buffer size to your desired value
5. Change the sample rate to a different value (in my case I usually set it from 44.1 kHz to 48 kHz)
6. Click OK to close the ASIO driver settings
7. Click somewhere in FL Studio so it refocuses and re-connects to the driver. The project's sample rate is still set at 44.1 kHz, so the interface's sample rate will be set back to 44.1 kHz.

This series of steps is cumbersome to go through.


## What it does

1. Opens a terminal window with a menu of the buffer sizes the driver actually offers. Opening this window also removes focus from FL Studio, which is what triggers Auto Close to detach from the ASIO driver. The user is able to then directly select the buffer size they want.
2. Terminates **all** `digicheck.exe` processes (DigiCheck holds the ASIO driver).
3. Opens or reuses **Fireface USB Settings** and waits until the sample-rate and buffer fields become editable.
4. Gets the available buffer sizes for this interface model, displays and applies the selected value.
5. Steps the sample rate up by one listed value and clicks **OK**. RME tears down and rebuilds its WDM devices on that change.
6. Reopens the same DigiCheck instances that were previously running (if any of them were) from the same executable path.
7. Closes the console on success.


## Requirements

- Windows with the RME Fireface USB driver installed (tested against the driver for the RME Fireface UCX, version 1.277)
- The RME control panel at `C:\Program Files\RME\Fireface\firefaceusb_x64.exe`
- Windows PowerShell 5.1 or later
- FL Studio with **Auto Close** enabled while the tool runs. Other DAWs should be compatible when running this tool without having to close them first, as long as they have a way to temporarily suspend their ASIO connection.
- No other ASIO client application holding the driver

## Install and use

Clone this repository, then either double-click `Reset Rme Wdm.cmd` or set a hotkey/macro to launch it.

Usage with FL Studio:

1. Open FL Studio's audio settings and enable **Auto Close** if not already on.
2. Run `Reset Rme Wdm.cmd` (or press your hotkey).
3. A terminal appears with the different buffer-size options. Press a number key to make a selection, or use Up/Down and Enter. Press Esc to cancel.
4. Wait about a second for the process to complete, click somewhere in FL to re-focus the window, then disable Auto Close in FL Studio afterward if you want it off.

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


Sample-rate selection is deliberately one step upward, wrapping to the lowest rate at the top of the list. There is no need to switch it back (see last step of [Manual Workaround](#manual-workaround)).


## Safety and limitations

- The script force-kills every `digicheck.exe` process and restarts the same number of instances from the same executable paths afterward. Unsaved DigiCheck state is not preserved.
- If the sample rate dropdown menu is grayed out, the script stops with an error. FL Studio must have Auto Close enabled and no other ASIO app may hold the driver for the sample rate dropdown menu to be available.
- It does not close FL Studio or other ASIO applications for you.
- If the DAW does not restore its rate, the driver stays at the stepped-up value. Running the tool again steps it up again, wrapping at the top of the list. Use `-Action SetRate -Rate 44100` to set an exact rate when ASIO is released.
- Control IDs and dialog layout are driver-specific. If RME changes them, use `-Action Probe` to inspect the dialog.
- The tool automates a visible desktop session (meaning you will see the settings window appear and actions being performed). It cannot work in a non-interactive session or with redirected console input.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| `Sample Rate is greyed out` | Enable Auto Close in FL Studio, close other ASIO apps, and retry. If nothing works, reboot your computer and try again. |
| `Fireface USB Settings did not close after the sample-rate change` | Click OK manually if the dialog is still open, then retry. |
| Menu does not accept number keys | Run the `.cmd` from Explorer or a normal terminal; redirected stdin cannot be read. |
| WDM audio still dead | Confirm the WDM playback device is selected in Windows sound settings, and check that the rate change was actually done. |
| Sample rate stays to the wrong value after running the tool | Your DAW did not restore it. Use `-Action SetRate -Rate <your rate>` with ASIO released. |
