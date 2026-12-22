# windows_tools

Small tweaks for a Windows laptop that more than one project can use. Uses PowerShell 7 when
it is installed in `%ProgramFiles%\PowerShell\7`, else Windows PowerShell 5.1: the `.cmd` files, the hidden
background processes and the RGB webcam tasks. A script you run yourself stays in the PowerShell you run it from.

| Script | What |
|---|---|
| `Toggle-RgbWebcam.cmd` | Double-click: RGB webcam off / on |
| `Toggle-PcAwake.cmd` (`.ps1`) | Double-click: laptop stays awake with the lid closed or idle / normal sleep |
| `Toggle-HotspotHold.cmd` (`.ps1`) | Double-click: iPhone leaves its hotspot on when unplugged, for 60 minutes / normal |
| `Toggle-WifiWithWired.ps1` | Right-click > Run with PowerShell: Wi-Fi may stay connected next to a wired connection (the iPhone's USB tether) / Windows' default |
| `Set-RgbWebcam.ps1` | The RGB webcam tool, with holds |
| `Set-PcAwake.ps1` | The sleep tool, with holds |
| `Set-HotspotHold.ps1` | Tells the iPhone to leave Personal Hotspot on when unplugged, with holds |
| `Invoke-SessionHolds.ps1` | What projects call: all holds for one process, at its start and end |
| `lib\Holders.ps1` | Shared by the three tools |
| `lib\Open-PhoneFiles.py` | Opens Files on the iPhone for a few seconds (`Set-HotspotHold.ps1 -RefreshPhone`) |

## Use from a project

Clone this repo next to the projects (`<scripts root>\windows_tools`), or point
`$env:WINDOWS_TOOLS_REPO` at it.

```powershell
& <windows_tools>\Invoke-SessionHolds.ps1 -Hold -HolderPid $PID -HolderName my-tool
& <windows_tools>\Invoke-SessionHolds.ps1 -Release -HolderPid $PID
```

It prints one `PC sleep:`, one `iPhone hotspot:` and one `RGB webcam:` line, never throws and never exits.
`-SkipRgbWebcam <reason>` / `-SkipPcAwake <reason>` / `-SkipHotspot <reason>` leave that one alone (the companion
passes `-SkipHotspot` unless its phone address is `172.20.x.x`); `-Release -HolderPid 0`
drops only holders whose process has ended. Holds are counted per process, so several sessions can
overlap: each setting comes back when the last one ends.

| Project | Hook | Turn off |
|---|---|---|
| [3d_playlist_local](https://github.com/dsouzaankit/3d_playlist_local), [global_rand_3d_playlist](https://github.com/dsouzaankit/global_rand_3d_playlist) | `individual_transcode\Invoke-PlaylistPcHolds.ps1` (same file in both): workflow start, quit cleanup, and End session / natural end for killed windows | `rgbWebcamOff` / `pcAwake`: `false` in `quest\playlist-quest.json`, or `$env:PLAYLIST_RGB_WEBCAM` / `$env:PLAYLIST_PC_AWAKE` = `'0'` |
| [ios_3d_loop_segments](https://github.com/dsouzaankit/ios_3d_loop_segments) PC companion | `windows\lib\WindowsToolsPath.ps1`: companion start, quit, and the console-X watchdog | `-KeepRgbWebcam` / `-AllowPcSleep` |

## Set-RgbWebcam.ps1

Turns the laptop's RGB webcam off (or back on), so Windows Hello face unlock uses the IR webcam on
its own and works in low light. The IR camera is never touched, and the script refuses to disable
anything when it can't see an IR camera.

**By hand: double-click `Toggle-RgbWebcam.cmd`.** It turns the RGB webcam off if it is on, or on if it
is off, shows the cameras and waits for Enter. Turning it on also cancels a pending turn-on from
the companion or a workflow (see Holds); their next start turns it off again.

```powershell
.\Set-RgbWebcam.ps1 -Register    # once: one UAC prompt, adds two elevated Task Scheduler tasks
.\Set-RgbWebcam.ps1              # RGB webcam off
.\Set-RgbWebcam.ps1 -Enable      # RGB webcam on
.\Set-RgbWebcam.ps1 -Toggle      # off if on, on if off (what Toggle-RgbWebcam.cmd runs)
.\Set-RgbWebcam.ps1 -Status      # cameras + whether the tasks are registered
.\Set-RgbWebcam.ps1 -Unregister  # remove the tasks
```

`-Register` adds `\WindowsTools\RgbWebcamOff` and `\WindowsTools\RgbWebcamOn`. They run a fixed
command (stored in the task, not this file) with highest privileges, so later non-admin runs switch
the camera without a UAC prompt. Without them, a non-admin run asks for UAC (`-NoPrompt`: warn and
stop instead). The tasks keep the PowerShell found at that time: run `-Register` again after installing
or removing PowerShell 7.

### Holds (several tools at once)

```powershell
& .\Set-RgbWebcam.ps1 -Hold -HolderPid $PID -HolderName my-tool -NoPrompt -PassThru -Quiet
& .\Set-RgbWebcam.ps1 -Release -HolderPid $PID -NoPrompt -PassThru -Quiet
```

A hold records the process and turns the RGB webcam off; a release drops it (plus any holder whose
process has ended). The webcam comes back on only when no holder is left, and only if a hold turned
it off, so a webcam you turned off yourself stays off.

The last release does not turn it on at once: it comes back on 30 minutes later (`-DelayMinutes`,
0 = at once), so face unlock still works in the dark right after a session ends. A hidden waiter
process (`-EnableWhenDue`, started by the release) does it through the `RgbWebcamOn` task; a new
hold before then cancels it, and a later release keeps the earlier time. After a reboot or
sign-out the next release starts a new waiter (turning it on at once if the time has passed);
`-Enable` or `-Toggle` (`Toggle-RgbWebcam.cmd`) turns it on now. Every message that leaves the
webcam off (hold, still held, back on at ...) ends with "Turn it on now: double-click
...\Toggle-RgbWebcam.cmd", so the companion's and the workflows' console lines say how. `-Status`
lists the holders and the pending time. State:
`%TEMP%\windows-tools-rgb-webcam-holds.json`; waiter log: `%TEMP%\windows-tools-rgb-webcam.log`.

Never throws (Disable / Enable / Hold / Release): no webcam ends with "nothing to do"; no IR webcam,
tasks not registered, UAC declined or a failed task ends with a warning (`-PassThru`: `Ok = $false`).

## Set-PcAwake.ps1

Keeps the laptop from sleeping on lid close or when idle, on battery or plugged in, while a holder
process runs. No admin rights, no setup.

**By hand: double-click `Toggle-PcAwake.cmd`** (or right-click `Toggle-PcAwake.ps1` > Run with
PowerShell). Nothing else has to be running. The first click keeps the laptop awake until you click
again or the PC restarts; the second puts your sleep settings back, unless a workflow or the
companion still holds them (then they go back when that ends). It shows the result and waits for Enter.

```powershell
.\Set-PcAwake.ps1            # current values, holders, what goes back
.\Set-PcAwake.ps1 -Toggle    # on / off by hand (what Toggle-PcAwake runs)
.\Set-PcAwake.ps1 -Restore   # drop every holder and put the values back now
& .\Set-PcAwake.ps1 -Hold -HolderPid $PID -HolderName my-tool -PassThru -Quiet
& .\Set-PcAwake.ps1 -Release -HolderPid $PID -PassThru -Quiet
```

A hold saves the active power plan's values, then sets lid close = Do nothing and sleep after =
Never. They go back as soon as no holder is left:

- released: at once;
- holder killed or crashed: within about 5 s, by a hidden watcher process (`-Watch`);
- PC restarted during a hold: at the next sign-in (a `RunOnce` entry that runs
  `%TEMP%\windows-tools-pc-awake-restore.cmd`).

Awake is not full speed: on battery with the lid closed, the laptop may run very slowly (2026-12-19: about a
sixth of its speed, lid the likely cause), and this tool can't prevent that. For heavy work, plug it in or
leave the lid open.

A value you change during a hold is kept. The display may still turn off; Start > Sleep, the power
button and the critical battery action work as usual. State: `%TEMP%\windows-tools-pc-awake.json`;
log: `%TEMP%\windows-tools-pc-awake.log`.

### TBD: what slows the laptop with the lid closed on battery

Not proven yet. Seen once (2026-12-19, ASUS Vivobook S 14 S5406SA, Core Ultra 7 258V): an encode fell from 25 to
about 4.5 fps within seconds and stayed there until it was stopped, about 35 minutes later.

- Ruled out: sleep; battery alone (full speed for 3 minutes on battery first); the power plan's processor limits
  (battery: maximum state 100 %, no frequency cap, boost on); EcoQoS (that ffmpeg was exempt).
- Suspected: a power limit set by Intel Dynamic Tuning / Innovation Platform Framework or ASUS firmware when the
  lid closes. Windows does not log when the lid closes, so the lid itself is an inference.

Next steps:

1. Write a logger: a steady test load, and every second the clock speed, `% Performance Limit`, lid state and
   power source.
2. Run it about a minute in each state: battery + lid open, battery + lid closed, plugged in + lid closed,
   battery + lid open again. Slow only in the second = confirmed; the third shows whether plugging in avoids it,
   the fourth whether opening the lid clears it.
3. If confirmed, repeat in another ASUS fan mode to see whether that lifts the limit.

## Toggle-WifiWithWired.ps1

When a wired connection is up, Windows drops an automatically joined Wi-Fi once its traffic is low. Plugging in
the iPhone counts as wired (its USB tether), so the PC can leave the iPhone's hotspot a few minutes later although
the hotspot is still on. This script switches that off through the Windows policy value
`HKLM\SOFTWARE\Policies\Microsoft\Windows\WcmSvc\GroupPolicy\fMinimizeConnections` = `0`.

**By hand: right-click > Run with PowerShell**, then accept the UAC prompt. Run it again to remove the value
(Windows' default).

```powershell
.\Toggle-WifiWithWired.ps1           # on if off, off if on
.\Toggle-WifiWithWired.ps1 -Status   # show the setting and the adapters, change nothing
```

- Set it once and leave it on: it is not a hold, and it stays through restarts. A restart may be needed before
  Windows follows a change.
- It covers every network on this PC, not only the hotspot.
- It does not turn Wi-Fi on or join a network, and it does not change which connection carries the traffic.
- To check for a drop by Windows: Event Viewer > Applications and Services Logs > Microsoft > Windows >
  WLAN-AutoConfig, event 8003, "policy disabling auto connect on this interface".

## Set-HotspotHold.ps1

An iPhone automation turns Personal Hotspot off when the cable comes out. While a holder process runs
and this PC's Wi-Fi is on that hotspot, this script tells the automation not to, through one small file
in the iCloud Drive folder of the Shortcuts app:
`%USERPROFILE%\iCloudDrive\iCloud~is~workflow~my~workflows\hotspot_hold.txt`
(`$env:WINDOWS_TOOLS_HOTSPOT_HOLD_FILE` = another file).

| Content | Meaning |
|---|---|
| `0` | No hold: turn Hotspot off on unplug, as usual |
| `202612192340` | Leave Hotspot on until then (`yyyyMMddHHmm`, local time) |

**By hand: double-click `Toggle-HotspotHold.cmd`** (or right-click `Toggle-HotspotHold.ps1` > Run with
PowerShell). Nothing else has to be running, and the PC need not be on the hotspot. The first click
holds for 60 minutes and then ends by itself (not renewed); a second click within that time ends it
sooner. A workflow or the companion that still runs keeps its own hold either way, and one that ends
leaves yours in place: the file then says when your 60 minutes end. It shows the result and waits for
Enter.

For workflows and the companion, a hidden watcher (`-Watch`, started by the hold) checks every 5 s:

- Wi-Fi on the hotspot (`172.20.10.x`), also when it joins long after the hold: the time is kept 40 to
  60 minutes ahead.
- Last holder released, crashed or closed: `0`. Off the hotspot for 60 s: `0`.
- A session that ends releases its hold as the first step of its cleanup, so iCloud has the rest of the
  cleanup to bring the `0` to the phone. Unplugged before it arrives, the phone still leaves Hotspot on.
- PC dead or iCloud not syncing: the time passes by itself, within an hour.

**The phone's copy:** iOS may fetch a change late, but opening the Files app makes it look. So after every
change of the file (hold, renewal about every 20 minutes, toggle, back to `0`) the script runs itself hidden as
`-RefreshPhone`: it opens Files on the iPhone for 6 s over USB, then goes back to the app that was in front, or
to the Home Screen.

- Once per change, at least 15 s after it was written (iCloud uploads it first).
- A released hold (`-Release`) is the exception: the ending session calls `-RefreshPhone` at the end of its own
  cleanup, so Files does not get in the way of its USB steps. The companion waits for it; the playlist
  workflows use `-Background`.
- The app in front is covered for those seconds, which can pause a video. If you open another app meanwhile,
  that one stays.
- It needs the cable in, the phone unlocked with Developer Mode on, and a Python (3.9 to 3.13) with
  `pymobiledevice3`; otherwise it is skipped.
- Phone locked (it refuses to open Files): a hidden process follows the phone's live log over USB and opens
  Files right after the unlock. The session does not wait for it. It ends when the cable comes out, or 60
  minutes after the file last changed: the phone's old hold has passed by then anyway. Keep the cable in for
  about 15 s after unlocking.
- Killing iCloud Drive's sync daemon (`bird`) over USB is no way around the lock: on a locked phone it stayed
  stopped for minutes. Killed together with `fileproviderd` both restarted in 2 s, but no fetch was seen.
- Phone not answering: stopped after 36 s. The phone then gets the file whenever iOS next syncs, or at the next
  change or session end. The result is in the log (`refresh:`).

The USB tether alone does not count, since it ends with the cable. The file only answers the moment of
unplugging: when the last session ends with the phone already unplugged, nothing turns Hotspot off.
State and log: `%TEMP%\windows-tools-hotspot-hold.json` / `.log`. `.\Set-HotspotHold.ps1` shows the status.

### On the iPhone (once)

Open the iCloud link for `Hotspot Off Unless Held` in
[env_setup/ios_3d_loop_segments](https://github.com/dsouzaankit/ios_env_setup/blob/main/ios_3d_loop_segments/README.md)
and tap **Add Shortcut**. Or build it by hand, as a new shortcut named `Hotspot Off Unless Held`:

1. **Get File from Folder**: folder **Shortcuts**, path `hotspot_hold.txt`, **Error If Not Found** off.
2. **Get Text from Input**: the *File*.
3. **Get Numbers from Input**: the *Text*. Rename the result `Hold Until`.
4. **Format Date**: *Current Date* (pick it: with the date left empty, `Now` is empty and Hotspot stays
   on), format **Custom**, `yyyyMMddHHmm`.
5. **Get Numbers from Input**: the *Formatted Date*. Rename the result `Now`.
6. **If** `Hold Until` **is greater than** `Now`: leave this part empty. **Otherwise**:
   **Set Personal Hotspot** Off.

Run it once by hand and choose **Always Allow**. Then make the **Charger** > **Is Disconnected**
automation run this shortcut. Only that automation runs it: no PC script does. The older plain `Hotspot Off`
shortcut is no longer needed.

### If the shortcut does the wrong thing

1. **What the PC wrote, and when:** `%TEMP%\windows-tools-hotspot-hold.log`.
2. **What the phone has:** open `hotspot_hold.txt` in Files > iCloud Drive > Shortcuts. An older value means
   iCloud has not brought the new one yet.
3. **Test both ways**, with no hold running on the PC: `0` turns Hotspot off, a time later today leaves it
   on. Then put `0` back.

Debugging the shortcut itself (show its variables, common causes, read a shared link on the PC):
[env_setup/ios_shortcuts](https://github.com/dsouzaankit/ios_env_setup/blob/main/ios_shortcuts/README.md).
