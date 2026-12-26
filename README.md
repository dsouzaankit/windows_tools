# windows_tools

Small tweaks for a Windows laptop that more than one project can use. Uses PowerShell 7 when
it is installed in `%ProgramFiles%\PowerShell\7`, else Windows PowerShell 5.1: the `.cmd` files, the hidden
background processes and the RGB webcam tasks. A script you run yourself stays in the PowerShell you run it from.

| Script | What |
|---|---|
| `Toggle-RgbWebcam.cmd` | Double-click: RGB webcam off / on |
| `Toggle-PcAwake.cmd` (`.ps1`) | Double-click: laptop stays awake with the lid closed or idle / normal sleep |
| `Toggle-HotspotHold.cmd` (`.ps1`) | Double-click: iPhone leaves its hotspot on when unplugged, for 90 minutes / normal |
| `Toggle-WifiWithWired.ps1` | Right-click > Run with PowerShell: Wi-Fi may stay connected next to a wired connection (the iPhone's USB tether) / Windows' default |
| `Toggle-LockScreenWallpaper.cmd` (`.ps1`) | Double-click: lock screen wallpaper white with black shapes / yours |
| `DoubleCtrl-ScreenLight.cmd` (`.ps1`) | Double-click: this PC's screen as a lamp on / off, the same as double-tap Ctrl during a Quest session |
| `Set-RgbWebcam.ps1` | The RGB webcam tool, with holds |
| `Set-PcAwake.ps1` | The sleep tool, with holds |
| `Set-HotspotHold.ps1` | Tells the iPhone to leave Personal Hotspot on when unplugged, with holds |
| `Invoke-SessionHolds.ps1` | What projects call: all holds for one process, at its start and end |
| `lib\Holders.ps1` | Shared by the three tools |
| `lib\QuestToolsPath.ps1` | Finds quest_tools for `Toggle-LockScreenWallpaper.ps1` and `DoubleCtrl-ScreenLight.ps1` |
| `lib\Send-HoldByBluetooth.ps1` | Has the iPhone fetch and save the hold (`Set-HotspotHold.ps1 -RefreshPhone`); uses `lib\Connect-PhoneBluetooth.ps1`, `lib\Restart-PcBluetooth.ps1`, `lib\LocalNames.ps1` and `lib\PhoneBluetooth.ps1` |
| `lib\PhoneWifiReset.ps1` | Has the iPhone switch its Wi-Fi off and on ([iPhone Wi-Fi reset](#iphone-wi-fi-reset)); uses the same four files |
| `lib\PhoneTorch.ps1` | Lights the iPhone's torch for a minute ([iPhone torch](#iphone-torch)); uses the same four files |

## Set up on a PC

Nothing in this repo is tied to one PC, user name or drive letter. Scripts find each other from their own folder, and
state and logs are in `%TEMP%`. Windows 10 (1809 or later) or 11. Each part works without the others; what a PC lacks
(webcam, IR camera, lid, Bluetooth, iCloud) is reported or skipped.

| For | Once per PC |
|---|---|
| RGB webcam | `.\Set-RgbWebcam.ps1 -Status` must show the Windows Hello camera as `IR`; if not, set `WINDOWS_TOOLS_IR_PATTERN` (below). Then `-Register` |
| PC awake | Nothing |
| iPhone hotspot hold | iCloud for Windows with iCloud Drive on, and the Bluetooth row |
| Everything over Bluetooth (hold, Wi-Fi reset, torch) | PowerShell 7 in `%ProgramFiles%\PowerShell\7` and allowed through the firewall (below); the iPhone paired (Phone Link); on the iPhone, a Bluetooth automation for this PC for each shortcut |

If Windows has not already asked about PowerShell 7 and the firewall, allow it in a PowerShell 7 run as administrator:

```powershell
New-NetFirewallRule -DisplayName 'PowerShell 7' -Direction Inbound -Action Allow -Profile Private,Public -Program "$env:ProgramFiles\PowerShell\7\pwsh.exe"
```

Optional user environment variables, for a PC or phone that differs (programs already running see them after a restart):

| Variable | Default |
|---|---|
| `WINDOWS_TOOLS_REPO` | Read by the projects: this folder, when it is not next to them |
| `WINDOWS_TOOLS_IR_PATTERN` | Regex for the IR camera's name: `\bIR\b\|Infrared`. Run `-Register` again after changing it |
| `WINDOWS_TOOLS_PHONE_NAME` | Any paired device with *iPhone* in its name |
| `WINDOWS_TOOLS_HOTSPOT_HOLD_FILE` | `%USERPROFILE%\iCloudDrive\iCloud~is~workflow~my~workflows\hotspot_hold.txt` |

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

## Toggle-LockScreenWallpaper.ps1

Switches the lock screen between white with large black shapes (a lamp for a dark room; the shapes are for a
headset's cameras) without widgets (news, weather) and your own wallpaper, with Windows Spotlight and widgets as
you had them. No admin rights. Needs [quest_tools](https://github.com/dsouzaankit/quest_tools), next to this repo or at
`$env:QUEST_TOOLS_REPO`: its `Set-QuestLockPicture.ps1` does the work.

**By hand: double-click `Toggle-LockScreenWallpaper.cmd`.** It shows the result and waits for Enter.

```powershell
.\Toggle-LockScreenWallpaper.ps1           # white if yours, yours if white
.\Toggle-LockScreenWallpaper.ps1 -Status   # show which one is set, change nothing
```

- Quest sessions set the white one when they start and put yours back when the last one ends, also after a toggle
  by hand. Toggled to yours during a session, it can turn white again when the room light is used on a locked PC.
- While white is set, your wallpaper and settings are remembered in `%TEMP%\quest-room-light\lock-before.json`.

## DoubleCtrl-ScreenLight.ps1

This PC's screen as a lamp for a dark room: a white page with black shapes at full brightness, on or off. It does what
double-tap Ctrl does, but that shortcut only listens while a Quest session runs; this works any time. No key presses
are sent. Needs [quest_tools](https://github.com/dsouzaankit/quest_tools), found as above: its
`Set-QuestScreenLight.ps1` does the work, so either one switches off a light the other switched on.

**By hand: double-click `DoubleCtrl-ScreenLight.cmd`.** Its window closes by itself, or shows why it failed.

```powershell
.\DoubleCtrl-ScreenLight.ps1              # on if off, off if on
.\DoubleCtrl-ScreenLight.ps1 -State Off   # off (or On)
```

A click on the white page also turns it off, and so do 10 minutes. The rest:
[quest_tools, *Room light*](https://github.com/dsouzaankit/quest_tools#room-light).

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
holds for 90 minutes and then ends by itself (not renewed); a second click within that time ends it
sooner. A workflow or the companion that still runs keeps its own hold either way, and one that ends
leaves yours in place: the file then says when your 90 minutes end. It shows the result and waits for
Enter.

For workflows and the companion, a hidden watcher (`-Watch`, started by the hold) checks every 5 s:

- Wi-Fi on the hotspot (`172.20.10.x`), also when it joins long after the hold: the time is kept 30 to
  90 minutes ahead.
- Last holder released, crashed or closed: `0`. Off the hotspot for 60 s: `0`.
- A session that ends releases its hold as the first step of its cleanup, so the `0` is on the phone
  before you unplug it. Unplugged before it arrives, the phone still leaves Hotspot on.
- PC dead or nothing reaching the phone: the time passes by itself, within 90 minutes.

**How it reaches the phone:** by Bluetooth (`lib\Send-HoldByBluetooth.ps1`), in about 20 s, also while the
phone is locked and without the cable. After every change (hold, renewal about once an hour, toggle, back to
`0`) the PC connects to the phone by Bluetooth, then switches its own Bluetooth off for 6 s and on again.
The iPhone's automation for that disconnect runs `Save Hotspot Hold`, which fetches the value from `http://hotspotholder-pc.local:18770/hold`, saves it as
`hotspot_hold.txt` and reports back what it saved.

- The PC answers to that name and port only during those seconds. Any other disconnect (out of range, PC
  asleep) changes nothing; the shortcut then stops with a "could not connect" message.
- This PC's other Bluetooth devices drop out for those 6 s.
- iOS can skip the automation for 2 minutes after a run, mostly one that did not finish (its log:
  `rate-limiting with timeout=120 ... unfinished attempts in run history`, seen 2026-12-25). So a delivery the
  phone did not answer or confirm is tried once more after 2 minutes, for example after switching a hold on
  and off quickly.
- It needs the iPhone paired (Phone Link), near the PC and with Bluetooth on. It need not be connected: the PC
  connects by itself (`lib\Connect-PhoneBluetooth.ps1`), for about 6 s, then the iPhone closes the unused
  connection. So **Settings > Bluetooth** may show the PC as *Not Connected* in between; that is fine. (A phone without *iPhone* in its name: put its name in `$env:WINDOWS_TOOLS_PHONE_NAME`.)
- It also needs the phone on the PC's network (its hotspot counts), and PowerShell 7 with its inbound firewall rule.
- **No iPhone paired when a new hold starts** (workflow, companion or toggle): the `iPhone hotspot:` line
  says so. Whether the phone is in reach only shows at the delivery: see the log. Not checked while the PC is off the
  hotspot, so nothing is said when it joins later: see the log.
- **Not possible or not confirmed within 45 s:** the PC writes the file in its own iCloud Drive instead. The
  phone gets it whenever iOS syncs; unplugged before that, it goes by the old value. A session that ends tries
  Bluetooth a second time at the end of its cleanup (`-RefreshPhone`).
- The same disconnect starts `Toggle Wifi, Flash` ([iPhone Wi-Fi reset](#iphone-wi-fi-reset)), if that is set up. It gets
  `no` from this PC, so it resets nothing.

Tested 2026-12-24 with the PC on the phone's hotspot: a hold and the `0` after it were each saved on the phone
19 to 30 s after the change. Unplugged during the hold, Hotspot stayed on; unplugged after the `0`, it turned
off and the PC joined its other saved Wi-Fi by itself. An earlier test shortcut also worked with the phone
locked for a minute, on the hotspot and on Wi-Fi. Not tested yet: a whole session with its hourly renewal.

The USB tether alone does not count, since it ends with the cable. The file only answers the moment of
unplugging: when the last session ends with the phone already unplugged, nothing turns Hotspot off.
Current value, state and log: `%TEMP%\windows-tools-hotspot-hold.txt` / `.json` / `.log`. `.\Set-HotspotHold.ps1` shows the status.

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
automation run this shortcut.

Then the second shortcut: open the [iCloud link for `Save Hotspot Hold`](https://www.icloud.com/shortcuts/71c83cb2453b44ed9643796a9228316d)
and tap **Add Shortcut**. Or build it by hand, as a new shortcut named `Save Hotspot Hold`:

1. **Get Contents of URL**: `http://hotspotholder-pc.local:18770/hold`
2. **Get Text from Input**: *Contents of URL*.
3. **Save File**: the *Text*; **Ask Where to Save** off, folder **Shortcuts**, path `hotspot_hold.txt`,
   **Overwrite If File Exists** on.
4. **Get File from Folder**: folder **Shortcuts**, path `hotspot_hold.txt`.
5. **Get Text from Input**: that *File*.
6. **Get Contents of URL**: `http://hotspotholder-pc.local:18770/saved/` followed directly by the *Text* of
   step 5. This tells the PC what was saved; without it the PC falls back to iCloud every time.
   The file is read back (steps 4 and 5) because the *Text* of step 2 would only prove the download, not the save.

**Automation** > **Bluetooth** > this PC > **Is Disconnected** only > **Run Immediately** > run
`Save Hotspot Hold`. Each further PC needs its own pairing and automation, not another shortcut. Without
this second shortcut the hold still works, at iCloud's pace.

About `Hotspot Off Unless Held`: Only that automation runs it: no PC script does. The older plain `Hotspot Off`
shortcut is no longer needed.

### If the shortcut does the wrong thing

1. **What the PC sent, and when:** `%TEMP%\windows-tools-hotspot-hold.log`. The latest entries:

   ```powershell
   Get-Content "$env:TEMP\windows-tools-hotspot-hold.log" -Tail 15
   ```

   `refresh: the phone saved ...` = it arrived by Bluetooth. `refresh: not sent by Bluetooth (...)` = the
   reason, and the phone gets it when iCloud syncs. With `Second try by Bluetooth in 2 minutes`, another
   `refresh:` line follows then.
2. **What the phone has:** open `hotspot_hold.txt` in Files > iCloud Drive > Shortcuts. An older value means
   neither Bluetooth nor iCloud has brought the new one yet: see the `refresh:` line in that log.
3. **Test both ways**, with no hold running on the PC: `0` turns Hotspot off, a time later today leaves it
   on. Then put `0` back.

Debugging the shortcut itself (show its variables, common causes, read a shared link on the PC):
[env_setup/ios_shortcuts](https://github.com/dsouzaankit/ios_env_setup/blob/main/ios_shortcuts/README.md).

## iPhone Wi-Fi reset

For an iPhone that other devices on the same Wi-Fi cannot reach any more (seen on the `EDNA` router): the PC has
the phone switch its Wi-Fi off and on, over Bluetooth, also while it is locked. Not for the phone's own hotspot.
Moved here from ios_3d_loop_segments, which keeps only the Quest side.

```powershell
. <windows_tools>\lib\PhoneWifiReset.ps1    # PowerShell 7
$phone = '<the phone''s IP address>'
Invoke-PhoneWifiReset -PhoneHost $phone -TestBack { Test-Connection $phone -Count 1 -Quiet }
```

1. Connects to the paired iPhone, then switches this PC's Bluetooth off for 6 s and on again (other Bluetooth
   devices drop out too).
2. The iPhone's automation for that disconnect runs `Toggle Wifi, Flash`, which asks
   `http://togglehost-pc.local:18769/wifi-reset`. The PC answers `yes` once, only to `-PhoneHost` and only during a
   reset. The phone's Wi-Fi is then off for about 5-20 s.
3. `-TestBack` is asked from 8 s later, for up to 60 s, until it returns `$true`. The function returns `$true` then, else
   `$false`; `-Log` gets each line, the last one says why not.

There is one try per call. iOS can skip the automation for 2 minutes after a run, so wait that long before the next.

The phone is found by `-PhoneName`, else `$env:WINDOWS_TOOLS_PHONE_NAME`, else any iPhone. `Confirm-PhoneBluetooth
-PairedOnly` only checks that it is paired.

| Used by | When |
|---|---|
| ios_3d_loop_segments PC companion | **Open on Quest** fails and the Quest gets no answer from the phone (`windows\quest\PhoneWifiReset.ps1`) |
| 3d_playlist_local, global_rand_3d_playlist | The phone page a workflow opens at start fails the same way (through the companion's open script) |

iPhone setup (once: pairing, the `Toggle Wifi, Flash` shortcut, its Bluetooth automation) and what the log lines mean:
[ios_3d_loop_segments, *Automatic phone Wi-Fi reset*](https://github.com/dsouzaankit/ios_3d_loop_segments/blob/main/windows/quest/README.md#automatic-phone-wi-fi-reset).

## iPhone torch

Lights the iPhone's torch for 60 s, over Bluetooth, also while the phone is locked. For lighting a dark room for a
Quest headset (the Phone torch button on quest_tools' control page).

```powershell
. <windows_tools>\lib\PhoneTorch.ps1    # PowerShell 7
Invoke-PhoneTorch
```

It uses the `Toggle Wifi, Flash` shortcut and its Bluetooth automation ([iPhone Wi-Fi reset](#iphone-wi-fi-reset)): the PC's
Bluetooth goes off and on, the shortcut asks the PC, and the PC answers `torch` once instead of `yes`. `Save Hotspot Hold`
runs on the same disconnect and gets the current hold value, so the phone's hold stays right.

**On the iPhone, once:** in `Toggle Wifi, Flash` (until 2026-12-25 `Reset WiFi`, asking `wifiresetter-pc.local`; that address still
works), after the last **End If**, add:

1. **If** *Text* (the one from **Get Text from Input**) **is** `torch`
2. **Set Flashlight** On
3. **Wait** 60 seconds
4. **Set Flashlight** Off
5. **End If**

Without this branch the shortcut does nothing on `torch`. iOS can skip the automation for 2 minutes after a run that did not
finish, so a torch can delay a Wi-Fi reset right after it. Skipped when a reset or hold delivery is using the phone.

**Run `Invoke-PhoneTorch` once after setting it up, and unlock the phone if it asks.** On the first run after the shortcut got its new
address and the torch steps, iOS wanted Face ID; the next run lit the torch on the locked phone without it. Probably a
one-time permission for the new address or for the flashlight (not confirmed which), so expect it again after changing either.
If it asks every time: the shortcut's details > **Privacy** > **Allow Running When Locked** (if shown), and the automation on
**Run Immediately**.

Tested 2026-12-25 (iPhone 12, iOS 26): the phone asked the PC 22 s after the start on the first run, 2 s on the second.
