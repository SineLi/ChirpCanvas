"""Verify the module and native runtime dependencies in the HarmonyOS App Pack."""
import io
import json
import sys
from zipfile import ZipFile


with ZipFile(sys.argv[1]) as app:
    assert app.testzip() is None
    modules = [name for name in app.namelist() if name.endswith(".hap")]
    assert len(modules) == 1, modules
    metadata = json.loads(app.read("pack.info"))["summary"]["app"]
    with ZipFile(io.BytesIO(app.read(modules[0]))) as hap:
        settings = json.loads(hap.read("module.json"))["app"]
        assert settings["bundleName"] == metadata["bundleName"] == "com.sine.chirpcanvas"
        assert settings["versionName"] == metadata["version"]["name"]
        assert settings["versionCode"] == metadata["version"]["code"]
        assert settings["debug"] is False and settings["buildMode"] == "release"
        for library in ("libapp.so", "libflutter.so", "libsqlite3.so"):
            binary = hap.read(f"libs/arm64-v8a/{library}")
            assert binary[:6] == b"\x7fELF\x02\x01", library
            assert int.from_bytes(binary[18:20], "little") == 183, library
print(f"Verified HarmonyOS ARM64 Release App Pack {settings['versionName']}")
