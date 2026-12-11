# RV1103 first-board display assets

`first-board.zip` contains the reviewed `panel-v4` assets. Unpack it to the
resident service's `panel-v4/` directory and run `sha256sum -c SHA256SUMS` there.
The atlas includes the Gregorian date, lunar month and day (including leap
months), and all 24 solar terms for the resident calendar renderer.
The controller expects a clockwise rotation from 480×720 artwork to the
720×480 scan order. The six backgrounds and lighting tables follow the
approved preview's night, dawn, sunrise, day, sunset and dusk. The date,
fuzzy clock and solar times use centered white text with hard outlines. The
assets also include 256 species sprites indexed in deployed model order
and the approved 65% USB-C line-art frame. The first-board service draws the
pairing page on startup when unbound. After an RST reset the service draws
the same line-art frame and holds it until the next system boot.

The LUTs and 49-color palette originate from the prior ESP32 JD7601
ColorQual calibration and were verified on the RV1103 board on December 7,
2026. Group 0 and the B=5 group at byte 535 are disabled in the third
hold-phase LUT. Code 3 retains its original calibration. Glyphs are
rasterized from ZCOOL KuaiLe with Fredoka numerals at weight 460,
distributed under the included OFL licenses.

To regenerate the package from the bench sources, run
`scripts/build_panel_assets.py` with the preview directory, the ESP32
`epd_48_palette_gamma_00_11.csv`, the verified LUT directory, the approved
`bit1-usbc-65.raw` and an output archive path. The script requires Pillow,
NumPy and qrcode. `SHA256SUMS` records the exact deployable inputs so a
checkout needs only Python's standard zipfile module to unpack them.
