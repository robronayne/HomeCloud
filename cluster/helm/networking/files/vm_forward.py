"""Lets the cluster reach a few ports on the WSL VM.

Pods are not on the tailnet, only the Tailscale pod is. This runs beside it and passes
connections to the VM through it. Nothing else on the tailnet can be reached this way.
"""
import asyncio
import ipaddress
import os
import struct

VM = ipaddress.IPv4Address(os.environ["VM_ADDRESS"])
PORTS = [int(port) for port in os.environ["VM_PORTS"].split(",")]
SOCKS_HOST, SOCKS_PORT = os.environ["SOCKS_ADDRESS"].split(":")
# Listens this much higher, since a pod without root cannot use ports below 1024
OFFSET = 10000
CONNECT_TIMEOUT = 10
# How long one direction may stay open after the other has ended
LINGER = 60

reachable = {}


def note(port, error=None):
    """One line when a port stops or starts answering, not one for every attempt."""
    if reachable.get(port, True) != (error is None):
        print(f"ERROR The VM does not answer on port {port}: {error}" if error
              else f"INFO The VM answers on port {port} again", flush=True)
    reachable[port] = error is None


async def connect(port):
    reader, writer = await asyncio.open_connection(SOCKS_HOST, int(SOCKS_PORT))
    try:
        writer.write(b"\x05\x01\x00")  # SOCKS 5, no login
        if await reader.readexactly(2) != b"\x05\x00":
            raise OSError("Tailscale refused the proxy request")
        writer.write(b"\x05\x01\x00\x01" + VM.packed + struct.pack("!H", port))
        _, status, _, kind = await reader.readexactly(4)
        if status != 0:
            raise OSError(f"Tailscale could not connect, code {status}")
        # The address it connected from, which is not needed
        length = {1: 4, 4: 16}.get(kind) or (await reader.readexactly(1))[0]
        await reader.readexactly(length + 2)
        return reader, writer
    except BaseException:
        writer.close()
        raise


async def copy(reader, writer):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
        writer.write_eof()
    except OSError:
        pass


async def forward(port, reader, writer):
    upstream = None
    try:
        try:
            vm_reader, upstream = await asyncio.wait_for(connect(port), CONNECT_TIMEOUT)
        except (OSError, EOFError, asyncio.TimeoutError) as error:
            note(port, str(error) or type(error).__name__)
            return
        note(port)
        tasks = [asyncio.create_task(copy(reader, upstream)), asyncio.create_task(copy(vm_reader, writer))]
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        _, unfinished = await asyncio.wait(tasks, timeout=LINGER)
        for task in unfinished:
            task.cancel()
    finally:
        for side in (writer, upstream):
            if side:
                side.close()


async def main():
    servers = [
        await asyncio.start_server(lambda r, w, port=port: forward(port, r, w), "0.0.0.0", port + OFFSET)
        for port in PORTS
    ]
    print(f"INFO Passing ports {PORTS} to {VM}", flush=True)
    await asyncio.gather(*(server.serve_forever() for server in servers))


if __name__ == "__main__":
    asyncio.run(main())
