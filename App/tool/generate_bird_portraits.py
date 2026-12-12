"""从本地已审核原稿生成 App 的全身简图和圆形头像参数。"""

import json
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
MAX_IMAGE_SIDE = 256
AVATAR_SAMPLE_SIZE = 64
# 抽查与全量视觉复核后校准头像锚点，支持 (head_x, head_y) 或 (head_x, head_y, width_scale)。
AVATAR_HEAD_OVERRIDES: dict[str, tuple[float, float] | tuple[float, float, float]] = {
    "Acridotheres cristatellus": (0.72, 0.28),
    "Actinodura cyanouroptera": (0.69, 0.26),
    "Aegithalos caudatus": (0.67, 0.35),
    "Aix galericulata": (0.78, 0.48),
    "Anas acuta": (0.80, 0.33, 1.85),
    "Anas platyrhynchos": (0.70, 0.30),
    "Anas zonorhyncha": (0.67, 0.46),
    "Anastomus oscitans": (0.70, 0.14, 1.85),
    "Anser albifrons": (0.79, 0.46),
    "Anser anser": (0.80, 0.21, 1.8),
    "Anser cygnoides": (0.73, 0.16, 1.85),
    "Anser indicus": (0.71, 0.17),
    "Anser serrirostris": (0.74, 0.30),
    "Apus apus": (0.69, 0.34),
    "Arachnothera magna": (0.66, 0.27, 1.3),
    "Ardea alba": (0.74, 0.12, 1.9),
    "Ardea cinerea": (0.74, 0.11, 1.9),
    "Ardea coromanda": (0.73, 0.16, 1.9),
    "Ardea intermedia": (0.77, 0.15, 1.9),
    "Ardea purpurea": (0.73, 0.13, 1.85),
    "Ardeola bacchus": (0.77, 0.21, 1.8),
    "Asio otus": (0.61, 0.27, 1.25),
    "Astur gentilis": (0.77, 0.14, 1.8),
    "Athene noctua": (0.57, 0.29),
    "Aviceda leuphotes": (0.74, 0.25),
    "Aythya ferina": (0.69, 0.24),
    "Aythya fuligula": (0.70, 0.23),
    "Aythya nyroca": (0.70, 0.25),
    "Bambusicola thoracicus": (0.82, 0.44),
    "Botaurus sinensis": (0.72, 0.13, 1.85),
    "Botaurus stellaris": (0.75, 0.20, 1.8),
    "Bubo bubo": (0.73, 0.14, 1.65),
    "Bucephala clangula": (0.70, 0.34),
    "Butastur indicus": (0.76, 0.16, 1.65),
    "Buteo hemilasius": (0.77, 0.19, 1.7),
    "Cairina moschata": (0.71, 0.23),
    "Calidris alba": (0.70, 0.41),
    "Calidris ruficollis": (0.68, 0.27),
    "Centropus sinensis": (0.67, 0.25),
    "Ceryle rudis": (0.66, 0.28, 1.2),
    "Chalcophaps indica": (0.70, 0.23),
    "Chlidonias hybrida": (0.71, 0.30),
    "Chlidonias leucopterus": (0.69, 0.25),
    "Chloropsis hardwickii": (0.67, 0.29),
    "Chroicocephalus brunnicephalus": (0.68, 0.23),
    "Chroicocephalus ridibundus": (0.80, 0.21, 1.8),
    "Copsychus malabaricus": (0.69, 0.24),
    "Corvus corone": (0.68, 0.26),
    "Corvus macrorhynchos": (0.68, 0.27),
    "Crossoptilon crossoptilon": (0.87, 0.41),
    "Cyanopica cyanus": (0.67, 0.25),
    "Cygnus atratus": (0.71, 0.12, 1.85),
    "Cygnus columbianus": (0.76, 0.19, 1.9),
    "Cygnus cygnus": (0.76, 0.15, 1.85),
    "Dendrocitta formosae": (0.68, 0.25),
    "Dendrocopos major": (0.67, 0.23),
    "Dicrurus hottentottus": (0.70, 0.25),
    "Egretta garzetta": (0.72, 0.10, 2.0),
    "Enicurus leschenaulti": (0.70, 0.30),
    "Enicurus schistaceus": (0.70, 0.29),
    "Enicurus scouleri": (0.70, 0.34),
    "Eudynamys scolopaceus": (0.68, 0.26),
    "Falco cherrug": (0.75, 0.18, 1.75),
    "Falco tinnunculus": (0.78, 0.16, 1.8),
    "Fulica atra": (0.67, 0.28),
    "Gallinago gallinago": (0.58, 0.22, 1.3),
    "Gallus gallus": (0.82, 0.19, 1.8),
    "Glaucidium cuculoides": (0.50, 0.33),
    "Grus grus": (0.72, 0.14, 1.85),
    "Grus japonensis": (0.69, 0.12, 1.9),
    "Grus nigricollis": (0.75, 0.17, 1.85),
    "Gyps himalayensis": (0.77, 0.15, 1.85),
    "Haematopus ostralegus": (0.78, 0.20, 1.8),
    "Hemixos castanonotus": (0.67, 0.24),
    "Himantopus himantopus": (0.77, 0.14, 1.9),
    "Hirundo rustica": (0.68, 0.29),
    "Hydroprogne caspia": (0.72, 0.21, 1.7),
    "Hypsipetes leucocephalus": (0.67, 0.22),
    "Ictinaetus malaiensis": (0.78, 0.13, 1.9),
    "Lalage melaschistos": (0.68, 0.24),
    "Lanius sphenocercus": (0.69, 0.26),
    "Lanius tigrinus": (0.69, 0.25),
    "Larus mongolicus": (0.80, 0.26, 1.8),
    "Larus vegae": (0.78, 0.19, 1.85),
    "Larvivora cyane": (0.69, 0.30),
    "Leucogeranus leucogeranus": (0.75, 0.16, 1.9),
    "Linaria flavirostris": (0.68, 0.33, 1.45),
    "Lophospiza trivirgata": (0.69, 0.23),
    "Mareca falcata": (0.70, 0.24, 1.45),
    "Mareca penelope": (0.79, 0.40),
    "Megaceryle lugubris": (0.68, 0.30, 1.35),
    "Mergus merganser": (0.71, 0.38),
    "Milvus migrans": (0.80, 0.17, 1.85),
    "Monticola solitarius": (0.69, 0.33),
    "Netta rufina": (0.72, 0.24),
    "Numenius madagascariensis": (0.72, 0.19, 1.8),
    "Numenius phaeopus": (0.71, 0.19, 1.75),
    "Nycticorax nycticorax": (0.75, 0.22, 1.85),
    "Parayuhina diademata": (0.71, 0.30),
    "Pericrocotus speciosus": (0.69, 0.35),
    "Periparus ater": (0.69, 0.37),
    "Periparus venustulus": (0.70, 0.35),
    "Phalacrocorax carbo": (0.75, 0.15, 1.85),
    "Phasianus colchicus": (0.88, 0.29),
    "Phoenicurus auroreus": (0.67, 0.29),
    "Phoenicurus schisticeps": (0.68, 0.36),
    "Platalea minor": (0.71, 0.13, 1.85),
    "Prinia inornata": (0.69, 0.40),
    "Psilopogon asiaticus": (0.69, 0.31),
    "Pterorhinus perspicillatus": (0.67, 0.29),
    "Pyrrhocorax pyrrhocorax": (0.68, 0.29),
    "Rubigula flaviventris": (0.71, 0.25),
    "Saundersilarus saundersi": (0.71, 0.25),
    "Sitta europaea": (0.70, 0.43),
    "Sitta nagaensis": (0.69, 0.42),
    "Sitta villosa": (0.69, 0.30),
    "Spatula clypeata": (0.70, 0.21, 1.3),
    "Spatula querquedula": (0.68, 0.22),
    "Spilopelia chinensis": (0.70, 0.28),
    "Spizixos canifrons": (0.69, 0.24),
    "Spizixos semitorques": (0.69, 0.30),
    "Tachyspiza soloensis": (0.69, 0.23),
    "Tachyspiza virgata": (0.69, 0.25),
    "Tadorna ferruginea": (0.69, 0.32),
    "Terpsiphone incei": (0.69, 0.26),
    "Tringa brevipes": (0.68, 0.30, 1.5),
    "Tringa nebularia": (0.75, 0.26, 1.85),
    "Tringa stagnatilis": (0.72, 0.34),
    "Troglodytes troglodytes": (0.68, 0.36),
    "Turdus cardis": (0.69, 0.32),
    "Turdus mandarinus": (0.69, 0.27),
    "Turdus pallidus": (0.68, 0.30),
    "Turdus ruficollis": (0.69, 0.28),
    "Upupa epops": (0.63, 0.27, 1.25),
    "Xenus cinereus": (0.64, 0.41),
    "Yuhina nigrimenta": (0.70, 0.31),
}


def avatar_coverage(image: Image.Image, x: float, y: float, width_scale: float) -> float:
    """模拟列表的圆形裁切，防止包内存在图却在头像处完全透明。"""
    size = AVATAR_SAMPLE_SIZE
    circle = Image.new("L", (size, size))
    ImageDraw.Draw(circle).ellipse((0, 0, size - 1, size - 1), fill=255)
    step = image.width / (size * width_scale)
    left = x * image.width - size * step / 2
    top = y * image.height - size * step / 2
    alpha = image.getchannel("A").transform(
        (size, size), Image.Transform.AFFINE, (step, 0, left, 0, step, top)
    )
    opaque_pixels = sum(ImageChops.multiply(circle, alpha).histogram()[1:])
    return opaque_pixels / circle.histogram()[255]


def main() -> None:
    catalog = json.loads(
        (ROOT / "nano/firmware/config/species_catalog.json").read_text(encoding="utf-8")
    )
    anchors_path = ROOT / "Artworks/portrait_anchors.json"
    anchors = json.loads(anchors_path.read_text(encoding="utf-8-sig"))["entries"]
    by_name = {row["scientificName"]: row for row in anchors}
    species = sorted(catalog["species"], key=lambda row: row["deployment_index"])
    if len(by_name) != len(anchors) or by_name.keys() != {
        row["scientific_name"] for row in species
    }:
        raise ValueError("Approved portrait anchors must match the deployment catalog")

    if not AVATAR_HEAD_OVERRIDES.keys() <= by_name.keys():
        unknown = sorted(AVATAR_HEAD_OVERRIDES.keys() - by_name.keys())
        raise ValueError(f"Unknown species in AVATAR_HEAD_OVERRIDES: {unknown}")

    output = ROOT / "App/assets/birds"
    output.mkdir(parents=True, exist_ok=True)
    lines = [
        "// Generated by App/tool/generate_bird_portraits.py.",
        "part of 'bird_catalog.dart';",
        "",
        "const _bundledBirdPortraits = <int, BirdPortrait>{",
    ]
    for row in species:
        index = row["deployment_index"]
        name = row["scientific_name"]
        anchor = by_name[name]
        filename = f"{index:03}.webp"
        with Image.open(ROOT / anchor["imagePath"]) as source:
            size = anchor["sourceSize"]
            if source.size != (size["width"], size["height"]):
                raise ValueError(f"{source.filename}: image size changed after anchor review")
            image = source.convert("RGBA")
            # 只缩小文件体积，保留整个画布和与原稿一致的头像锚点。
            image.thumbnail((MAX_IMAGE_SIDE, MAX_IMAGE_SIDE), Image.Resampling.NEAREST)
            image.save(output / filename, "WEBP", lossless=True, method=6)
        center = anchor["headCenter"]
        override = AVATAR_HEAD_OVERRIDES.get(name)
        if override is None:
            head_x, head_y, width_scale = center["x"], center["y"], anchor["widthScale"]
        elif len(override) == 2:
            head_x, head_y = override
            width_scale = anchor["widthScale"]
        else:
            head_x, head_y, width_scale = override
        if avatar_coverage(image, head_x, head_y, width_scale) < 0.15:
            raise ValueError(f"{name}: too little of the bird is visible inside its avatar")
        fields = [
            f"'assets/birds/{filename}'",
            f"Offset({head_x}, {head_y})",
            str(width_scale),
            f"{image.width} / {image.height}",
        ]
        statement = f"  {index}: BirdPortrait({', '.join(fields)}),"
        if len(statement) <= 80:
            lines.append(statement)
        else:
            lines.extend([f"  {index}: BirdPortrait(", *(f"    {item}," for item in fields), "  ),"])
    lines.extend(["};", ""])
    target = ROOT / "App/lib/bird_portraits.g.dart"
    target.write_text("\n".join(lines), encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
