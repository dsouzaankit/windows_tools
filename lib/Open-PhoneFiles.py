#!/usr/bin/env python3
"""Open the Files app on the USB iPhone for a few seconds, then go back to the app that was in front.

Opening Files makes iOS fetch changed iCloud Drive files (here hotspot_hold.txt). Run by
Set-HotspotHold.ps1 -RefreshPhone. Needs pymobiledevice3 and Developer Mode on the phone.
With no app in front it ends on the Home Screen. If something else replaced Files meanwhile, that stays.

Usage: Open-PhoneFiles.py [seconds]
       Open-PhoneFiles.py --wait-unlock <seconds>   only wait until the phone is unlocked
Exit codes: 0 Files was open, 1 failed (details on stderr), 2 no iPhone on USB, 3 phone locked, or it
refused to open the app (what a locked screen does: lockdown does not show that lock).
--wait-unlock: 0 unlocked, 2 no iPhone on USB (or the cable came out), 5 not unlocked in time.
"""

from __future__ import annotations

import asyncio
import sys

FILES = "com.apple.DocumentsApp"
HOME = "com.apple.springboard"


def _log(msg: str) -> None:
    print(msg, file=sys.stderr, flush=True)


async def _front_app(device_info) -> str:
    """Bundle id of the app in front, or "" (Home Screen). System helpers outside an app folder don't count."""
    for p in await device_info.proclist():
        path = str(p.get("realAppName") or "")
        if p.get("foregroundRunning") and p.get("isApplication") and ("/Application/" in path or "/Applications/" in path):
            return str(p.get("bundleIdentifier") or "")
    return ""


async def wait_unlock(seconds: float) -> int:
    """Follow the phone's live log until it reports an unlock. Nothing is opened."""
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.services.syslog import SyslogService

    async def follow() -> int:
        lockdown = await create_using_usbmux()
        async for entry in SyslogService(service_provider=lockdown).watch():
            line = str(entry)
            # The second one also covers a phone unlocked just before this started.
            if "SystemLockState changed: Locked -> Unlocked" in line or (
                "Updating camera state" in line and "isLocked:no" in line
            ):
                return 0
        return 2

    try:
        return await asyncio.wait_for(follow(), seconds)
    except asyncio.TimeoutError:
        return 5
    except Exception as exc:  # noqa: BLE001
        _log(" ".join(f"{type(exc).__name__}: {exc}".split()))
        return 2


async def run(seconds: float) -> int:
    from pymobiledevice3.exceptions import PasswordRequiredError
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel
    from pymobiledevice3.services.dvt.instruments.device_info import DeviceInfo
    from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
    from pymobiledevice3.services.dvt.instruments.process_control import ProcessControl

    try:
        lockdown = await create_using_usbmux()
    except Exception as exc:  # noqa: BLE001
        _log(f"no device: {type(exc).__name__}: {exc}")
        return 2
    try:
        conn = await lockdown.start_lockdown_service("com.apple.mobile.installation_proxy")
        await conn.close()
    except PasswordRequiredError:
        return 3
    except Exception as exc:  # noqa: BLE001
        _log(f"lock probe: {type(exc).__name__}: {exc}")
    finally:
        try:
            await lockdown.close()
        except Exception:  # noqa: BLE001
            pass

    opened = False
    try:
        async with UserspaceRsdTunnel() as rsd:
            async with DvtProvider(rsd) as dvt, DeviceInfo(dvt) as info, ProcessControl(dvt) as pc:
                before = await _front_app(info)
                if before == FILES:  # already open: leave it first, so that opening it counts
                    await pc.launch(HOME, kill_existing=False)
                    await asyncio.sleep(1)
                await pc.launch(FILES, kill_existing=False)
                opened = True
                await asyncio.sleep(seconds)
                if before != FILES and await _front_app(info) == FILES:
                    await pc.launch(before or HOME, kill_existing=False)
    except PasswordRequiredError:
        return 0 if opened else 3
    except Exception as exc:  # noqa: BLE001
        _log(" ".join(f"{type(exc).__name__}: {exc}".split()))
        if opened:
            return 0
        return 3 if "Request to launch" in str(exc) else 1
    return 0


if __name__ == "__main__":
    if len(sys.argv) > 2 and sys.argv[1] == "--wait-unlock":
        raise SystemExit(asyncio.run(wait_unlock(float(sys.argv[2]))))
    raise SystemExit(asyncio.run(run(float(sys.argv[1]) if len(sys.argv) > 1 else 6)))
