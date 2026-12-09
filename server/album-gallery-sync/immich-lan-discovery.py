#!/usr/bin/python3
"""Publish Immich on the server's LAN interface through the existing Avahi daemon."""

from ipaddress import IPv4Address
import signal
import socket
import sys

import dbus
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

AVAHI = "org.freedesktop.Avahi"


def main(interface, address, port):
    address = str(IPv4Address(address))
    port = int(port)
    index = socket.if_nametoindex(interface)
    DBusGMainLoop(set_as_default=True)
    bus = dbus.SystemBus()
    server = dbus.Interface(bus.get_object(AVAHI, "/"), AVAHI + ".Server")
    group = dbus.Interface(bus.get_object(AVAHI, server.EntryGroupNew()), AVAHI + ".EntryGroup")
    loop = GLib.MainLoop()
    failures = []

    def check_state(state, error):
        if state in (3, 4):
            failures.append(str(error) or f"Avahi entry group state {state}")
            loop.quit()

    bus.add_signal_receiver(check_state, signal_name="StateChanged", dbus_interface=AVAHI + ".EntryGroup",
                            path=group.object_path)
    records = dbus.Array([dbus.ByteArray(f"address={address}".encode())], signature="ay")
    group.AddService(dbus.Int32(index), dbus.Int32(0), dbus.UInt32(0), "Immich", "_immich._tcp", "", "",
                     dbus.UInt16(port), records)
    group.Commit()
    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, lambda: (loop.quit(), False)[1])
    loop.run()
    group.Free()
    if failures:
        raise RuntimeError(failures[0])


if __name__ == "__main__":
    main(*sys.argv[1:])

