"""Read the last hour of the project host's aggregate connection events on macOS."""
from pathlib import Path
import json
import re
import subprocess


def fields(message, pattern):
    match = re.search(pattern, message, re.IGNORECASE)
    return "/".join(match.groups()) if match else "unavailable"


def summary(item):
    message = item.get("eventMessage", "")
    category = item.get("category", "")
    if category == "Session" and item.get("subsystem") == "local.neardesk.voicelab.host":
        # Never print arbitrary dynamic log strings or identifiers.
        for event in ("Saved verified device", "Control enabled by host", "Control revoked by host",
                      "Bonjour Mac available", "Bonjour request received", "Bonjour pinned invitation ready",
                      "Bonjour reply published", "Bonjour discovery unavailable", "Event access request by local user",
                      "Cannot prepare local device identity or Bonjour", "Direct access approved on Mac",
                      "Direct authenticated request", "Direct access ended", "Display options sent",
                      "Display selected by phone", "Personal Duo preference saved", "Saved direct ready",
                      "Multiple saved phones require selection", "Direct preference enabled", "Direct preference disabled"):
            if message == event:
                return event
        if re.fullmatch(r"Video capture=[0-9]{1,3} sent=[0-9]{1,3}|Screen access ready=(true|false)", message):
            return message
        if re.fullmatch(r"Video target=(30|60) decodedPerSecond=[0-9]{1,3}", message):
            return message
        if re.fullmatch(r"Event access ready=(true|false) restartSuggested=(true|false)", message):
            return message
        if message in ("First decoded frame, demo=true", "First decoded frame, demo=false"):
            return "First decoded frame acknowledged (" + ("synthetic)" if message.endswith("true") else "display)")
        return None
    if category == "listener":
        if "] start" in message:
            return "Invitation opened"
        if "Handling inbound connection" in message:
            return "Incoming connection"
        if re.search(r"\] cancel$", message):
            return "Listener closed"
    if category == "boringssl" and "TLS connected" in message:
        version = fields(message, r"version\((0x[0-9a-f]+)\)")
        return "TLS handshake OK, version=" + ("1.3" if version == "0x0304" else version)
    if category == "VTCompression":
        if "new compression session" in message:
            return "VideoToolbox encoder opened"
        if "invalidating compression session" in message:
            return "VideoToolbox encoded/dropped/elapsed_ms=" + fields(
                message, r"encoded\s+(\d+)\s+dropped\s+(\d+)\s+duration\s+([\d.]+)"
            )
    if category == "connection" and "bytes in/out:" in message:
        return (
            "Connection closed, bytes in/out=" + fields(message, r"bytes in/out:\s*(\d+)/(\d+)")
            + " retransmitted_bytes=" + fields(message, r"retransmitted bytes:\s*(\d+)")
        )
    return None


def main():
    root = Path(__file__).resolve().parents[1]
    binary = root / "NearDeskHost.app/Contents/MacOS/NearDeskHost"
    predicate = (
        'process == "NearDeskHost" AND processImagePath == ' + json.dumps(str(binary), ensure_ascii=False)
        + ' AND (subsystem == "com.apple.network" OR subsystem == "com.apple.coremedia" OR subsystem == "local.neardesk.voicelab.host")'
    )
    command = ["/usr/bin/log", "show", "--style", "ndjson", "--last", "1h", "--predicate", predicate]
    count = 0
    with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as process:
        for line in process.stdout:
            try:
                item = json.loads(line)
            except json.JSONDecodeError:
                continue
            if item.get("processImagePath") != str(binary):
                continue
            report = summary(item)
            stamp = item.get("timestamp", "")[:19]
            if report and re.fullmatch(r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d", stamp):
                print(stamp, report)
                count += 1
    if process.returncode:
        raise SystemExit("Cannot read this host's network and video events.")
    if not count:
        print("No matching local host metrics. This alone does not establish connection status.")


if __name__ == "__main__":
    main()
