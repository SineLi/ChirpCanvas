"""Verify the module and native runtime dependencies in the HarmonyOS App Pack."""
import io
import json
from pathlib import Path
import sys
from zipfile import ZipFile


app_scope = Path(__file__).resolve().parents[2] / "App/ohos/AppScope/app.json5"
expected = json.loads(app_scope.read_text(encoding="utf-8-sig"))["app"]
with ZipFile(sys.argv[1]) as app:
    assert app.testzip() is None
    modules = [name for name in app.namelist() if name.endswith(".hap")]
    assert len(modules) == 1, modules
    metadata = json.loads(app.read("pack.info"))["summary"]["app"]
    with ZipFile(io.BytesIO(app.read(modules[0]))) as hap:
        manifest = json.loads(hap.read("module.json"))
        settings = manifest["app"]
        assert settings["bundleName"] == metadata["bundleName"] == expected["bundleName"]
        assert settings["versionName"] == metadata["version"]["name"] == expected["versionName"]
        assert settings["versionCode"] == metadata["version"]["code"] == expected["versionCode"]
        assert settings["debug"] is False and settings["buildMode"] == "release"
        assert not any(
            entry["name"].startswith("appgallery_privacy_")
            for entry in manifest["module"].get("metadata", [])
        )
        for library in ("libapp.so", "libflutter.so", "libsqlite3.so"):
            binary = hap.read(f"libs/arm64-v8a/{library}")
            assert binary[:6] == b"\x7fELF\x02\x01", library
            assert int.from_bytes(binary[18:20], "little") == 183, library
print(f"Verified HarmonyOS ARM64 Release App Pack {settings['versionName']} ({settings['versionCode']})")
