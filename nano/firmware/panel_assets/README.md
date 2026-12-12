# RV1103 first-board display assets

`first-board.zip` contains the reviewed `panel-v4` assets. Unpack it to the
resident service's `panel-v4/` directory and run `sha256sum -c SHA256SUMS` there.
The atlas includes the Gregorian date, lunar month and day (including leap
months), and all 24 solar terms for the resident calendar renderer.
The controller expects a clockwise rotation from 480×720 artwork to the
720×480 scan order. The six backgrounds and lighting tables follow the
approved preview's night, dawn, sunrise, day, sunset and dusk. The date,
fuzzy clock and solar times use centered white text with hard outlines. The
assets also include the species sprites in deployed model order
and the approved 65% USB-C line-art frame. The first-board service draws the
pairing page on startup when unbound. After an RST reset the service draws
the same line-art frame and holds it until the next system boot.

The LUTs and 49-color palette originate from the prior ESP32 JD7601
ColorQual calibration and were verified on the RV1103 board on December 7,
2026. Group 0 and the B=5 group at byte 535 are disabled in the third
hold-phase LUT. Code 3 retains its original calibration. Glyphs are
rasterized from ZCOOL KuaiLe with Fredoka numerals at weight 460,
distributed under the included OFL licenses.

## Field model catalog 2

Five binary-alpha portraits from the approved artwork are in
`field-portraits/`. The first-board pack dithers them to the calibrated
49-color palette. Their deployment indices match `config/field_rolling_labels.json`.

| Output | Portrait | Size | Artwork reference |
| ---: | --- | --- | --- |
| 52 | 喜鹊 · *Pica serica* | Medium | Adapted from the approved Tibetan magpie portrait |
| 54 | 红头长尾山雀 · *Aegithalos concinnus* | Small | [懂鸟 reference page](https://dongniao.net/nd/7488) |
| 186 | 鹊鸲 · *Copsychus saularis* | Medium | [懂鸟 reference page](https://dongniao.net/nd/8835) |
| 191 | 棕头鸦雀 · *Sinosuthora webbiana* | Small | [懂鸟 reference page](https://dongniao.net/nd/8182) |
| 221 | 星头啄木鸟 · *Yungipicus canicapillus* | Small | [懂鸟 reference page](https://dongniao.net/nd/3776) |

The four 懂鸟 pages identify shared photos as CC BY-SA 4.0. The source record
has yet to confirm the credit and license of each exact reference photo.
The archive contains the redrawn portraits in panel format.

Output 205 merges into 191 in the recognition policy. Its index record
points to one transparent pixel. The catalog marker in `birds.bin` lets
the resident service enable the five images on an updated pack and suppress
the six recycled IDs on a legacy pack. The other 250 sprite records retain
their dimensions and pixel data. The background, glyphs and waveform data
retain their original bytes.

To rebuild just the field sprites while reusing an existing checked pack,
run the following from `nano/firmware`.

```sh
python scripts/build_panel_assets.py --base panel_assets/first-board.zip \
  --output /path/to/first-board.zip
```

To regenerate the package from the bench sources, run
`scripts/build_panel_assets.py` with the preview directory, the ESP32
`epd_48_palette_gamma_00_11.csv`, the verified LUT directory, the approved
`bit1-usbc-65.raw` and an output archive path. The script requires Pillow,
NumPy and qrcode. `SHA256SUMS` records the exact deployable inputs so a
checkout needs only Python's standard zipfile module to unpack them.
