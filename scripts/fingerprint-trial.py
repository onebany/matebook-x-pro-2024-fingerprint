#!/usr/bin/python3
"""Interactive first-touch check via fprintd. No enrollment or persistent logs."""
import sys
from collections import Counter

import dbus
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

SERVICE = 'net.reactivated.Fprint'


def first_touch():
    bus = dbus.SystemBus(private=True)
    try:
        manager = bus.get_object(SERVICE, '/net/reactivated/Fprint/Manager')
        path = dbus.Interface(manager, SERVICE + '.Manager').GetDefaultDevice()
        device = dbus.Interface(bus.get_object(SERVICE, path), SERVICE + '.Device')
        loop = GLib.MainLoop()
        result = []

        def received(status, done):
            result.append(str(status))
            loop.quit()

        device.Claim('')
        try:
            device.connect_to_signal('VerifyStatus', received)
            device.VerifyStart('any')
            timer = GLib.timeout_add_seconds(20, loop.quit)
            try:
                print('Touch the sensor once, then lift.', flush=True)
                loop.run()
            finally:
                if result:
                    GLib.source_remove(timer)
                device.VerifyStop()
            return result[0] if result else 'timeout'
        finally:
            device.Release()
    finally:
        bus.close()


if __name__ == '__main__':
    DBusGMainLoop(set_as_default=True)
    counts = Counter()
    try:
        for n in range(1, 11):
            input(f'{n}/10: lift your finger and press Enter to begin: ')
            status = first_touch()
            counts[status] += 1
            print(status)
    except (KeyboardInterrupt, EOFError):
        print('Stopped.')
    except dbus.DBusException as error:
        sys.exit(error.get_dbus_name())
    print('First responses:', dict(counts))
