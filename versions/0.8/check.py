"""Load a local gamemode with the bundled, unmodified SMP Lua host. No game/network."""
import argparse
import hashlib
import json
import math
from pathlib import Path
import subprocess
import tempfile
from threading import Timer


def probe(sdk, mode, lua):
    player = "0" * 31 + "1"
    values = {}
    shared = {}
    logs = {}
    balances = {}
    with tempfile.TemporaryFile(mode="w+", encoding="utf-8") as errors, subprocess.Popen(
        [lua, "-E", str(sdk / "runtime/lua_host.lua"), str(mode), "1000"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors, text=True, encoding="utf-8",
    ) as host:
        def send(line):
            host.stdin.write(line + "\n")
            host.stdin.flush()

        def event(name, identity="-", value=""):
            send(f"{name} {identity} {value.encode().hex()} 1001")
            for line in host.stdout:
                kind, _, payload = line.rstrip("\r\n").partition(" ")
                if kind == "ok":
                    return payload
                if kind in {"chat", "dimension", "watch", "voicepeer", "seatstate", "publicmodel"}:
                    continue
                if kind == "kick":
                    raise ValueError(f"Probe player was kicked during {name}")
                if kind != "data":
                    break
                operation, owner, key, encoded = payload.split(" ")
                field = owner, key
                if owner=="-":
                    if operation=="get":
                        send("value "+shared[key] if key in shared else "missing")
                    elif operation in ("set","cas"):
                        old,new=encoded.split(":")
                        matched=operation=="set" or shared.get(key,"-")==old
                        if matched:
                            if new=="-": shared.pop(key,None)
                            else: shared[key]=new
                        send("value "+("31" if matched else "30"))
                    elif operation=="characters":
                        match,cursor,extra=encoded.split(":")
                        rows=[identity+"\tSDK Probe\t"+bytes.fromhex(values.get((identity,extra),"")).decode() for (identity,field),stored in values.items()
                              if field==key and stored==match and identity>cursor]
                        send("value "+"\n".join(sorted(rows)[:64]).encode().hex())
                    elif operation=="keys":
                        prefix="" if key=="-" else key
                        send("value "+"\n".join(sorted(k for k in shared if k.startswith(prefix))).encode().hex())
                    elif operation=="log":
                        logs.setdefault(key,[]).append(bytes.fromhex(encoded).decode())
                        send("value ")
                    elif operation=="readlog":
                        limit=int(encoded)
                        rows=logs.get(key,[])[-limit:] if limit else []
                        send("value "+"\n".join(rows).encode().hex())
                    else: raise ValueError(f"Unknown server store operation {operation}")
                    continue
                if operation in {"set", "charset"}:
                    values[field] = encoded
                if operation in {"get", "set", "charget", "charset"}:
                    send("value " + values[field] if field in values else "missing")
                elif operation == "recordget":
                    # The probe starts with no purchased business or item records.
                    send("value ")
                elif operation in balances:
                    send("value " + balances[operation].encode().hex())
                else:
                    raise ValueError(f"Test {operation} using an SMP server with storage")
            errors.seek(0)
            raise ValueError(f"Lua {name} failed or timed out: {errors.read().strip()}")

        timer = Timer(10, host.kill)
        timer.start()
        try:
            features = event("ready")
            for key, value in json.loads(event("initialdata")).items():
                values[player, key] = value.encode().hex()
            funds = event("openingfunds").split() or ["0", "0"]
            balances.update(zip(("balance", "stashbalance"), funds))
            event("serverstart")
            event("join", player, "0 0\nSDK Probe")
            return features, event("spawn", player)
        finally:
            timer.cancel()
            host.stdin.close()


def check(sdk, mode, lua):
    manifest = json.loads((sdk / "manifest.json").read_text(encoding="utf-8"))
    for name, digest in manifest["files"].items():
        path = (sdk / name).resolve()
        if not path.is_relative_to(sdk.resolve()):
            raise ValueError("Invalid SDK manifest path")
        if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
            raise ValueError(f"SDK file changed: {name}")
    mode = mode.resolve(strict=True)
    # Compile every local Lua module, including handlers that initialization may not load.
    files = sorted(mode.parent.glob("*.lua"))
    compile_code = "assert(loadfile(arg[0],'t')); os.exit(0)"
    for path in files:
        subprocess.run([lua, "-E", "-e", compile_code, "--", str(path)],
                       check=True, capture_output=True, text=True, encoding="utf-8", timeout=10)
    features, spawn = probe(sdk, mode, lua)
    pose = [float(x) for x in spawn.split()]
    if len(pose) != 5 or not all(math.isfinite(v) for v in pose):
        raise ValueError("Spawn must contain five finite numbers")
    return {"sdk": manifest["version"], "source_commit": manifest["source_commit"],
            "compiled_modules": len(files), "features": features.split(), "spawn": pose,
            "scope": "Lua initialization, join and spawn with in-memory player data"}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", type=Path)
    parser.add_argument("--lua", default="lua")
    args = parser.parse_args()
    try:
        print(json.dumps(check(Path(__file__).resolve().parent, args.mode, args.lua),
                         ensure_ascii=False, indent=2))
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f"SDK check failed: {error}\n")
