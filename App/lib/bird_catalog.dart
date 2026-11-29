import 'package:flutter/material.dart';

part 'deployment_species.g.dart';

/// A stable species identity from the frame's deployment catalog.
class BirdSpecies {
  const BirdSpecies(
    this.deploymentIndex,
    this.label,
    this.scientificName,
    this.englishName,
  );

  final int deploymentIndex;
  final String label;
  final String scientificName;
  final String englishName;

  @override
  bool operator ==(Object other) =>
      other is BirdSpecies && deploymentIndex == other.deploymentIndex;

  @override
  int get hashCode => deploymentIndex.hashCode;
}

extension BirdPresentation on BirdSpecies {
  _BirdPresentation? get _presentation => _presentations[deploymentIndex];

  BirdPortrait? get portrait => _presentation?.portrait;
  List<BirdPhoto> get photos => _presentation?.photos ?? const [];
  Color? get tint => _presentation?.tint;

  Color markerColorFor(Brightness brightness) {
    final color = _presentation?.markerColor;
    final hsl = color != null
        ? HSLColor.fromColor(color)
        : HSLColor.fromAHSL(1, (deploymentIndex * 137.508) % 360, 0.63, 0.37);
    return (brightness == Brightness.dark ? hsl.withLightness(0.70) : hsl)
        .toColor();
  }

  Uri get encyclopediaUri {
    final id = _presentation?.dongniaoId;
    if (id == null) {
      return Uri.https('dongniao.com', '/tools/taxonomy_avilist.html');
    }
    String part(String text) =>
        Uri.encodeComponent(text).replaceAll('%20', '+');
    return Uri.parse(
      'https://dongniao.net/nd/$id/'
      '${part(label)}/${part(englishName)}/${part(scientificName)}',
    );
  }
}

class _BirdPresentation {
  const _BirdPresentation(
    this.dongniaoId,
    this.portrait,
    this.photos,
    this.tint,
    this.markerColor,
  );

  final int dongniaoId;
  final BirdPortrait portrait;
  final List<BirdPhoto> photos;
  final Color tint;
  final Color markerColor;
}

// Only bundled illustrations with a verified crop and reference credits are
// listed here. Other catalog entries use the app's illustration fallback.
const _presentations = <int, _BirdPresentation>{
  212: _BirdPresentation(
    7201,
    BirdPortrait('assets/demo/bulbul.png', Offset(0.66, 0.38), 1.35, 192 / 175),
    [
      BirdPhoto(329427285, 'Kalvin Chan'),
      BirdPhoto(426347288, 'Jiao Sun (孙娇)'),
    ],
    Color(0xffe3ebd5),
    Color(0xff19624b),
  ),
  211: _BirdPresentation(
    7199,
    BirdPortrait(
      'assets/demo/red-whiskered.png',
      Offset(0.66, 0.28),
      1.23,
      192 / 257,
    ),
    [
      BirdPhoto(30951212, 'Sam Kieschnick', extension: 'jpeg'),
      BirdPhoto(30951215, 'Sam Kieschnick', extension: 'jpeg'),
    ],
    Color(0xfff7e9db),
    Color(0xffae4735),
  ),
  255: _BirdPresentation(
    10892,
    BirdPortrait(
      'assets/demo/white-eye.png',
      Offset(0.655, 0.385),
      1.33,
      192 / 175,
    ),
    [
      BirdPhoto(267693518, 'tlaloc27'),
      BirdPhoto(470601689, 'Millie Basden', extension: 'jpeg'),
    ],
    Color(0xffe4ecda),
    Color(0xff8c6008),
  ),
  14: _BirdPresentation(
    3334,
    BirdPortrait(
      'assets/demo/kingfisher.png',
      Offset(0.62, 0.44),
      1.2,
      192 / 175,
    ),
    [
      BirdPhoto(163772236, 'Alexis Lours'),
      BirdPhoto(163772175, 'Alexis Lours'),
    ],
    Color(0xffdcebe9),
    Color(0xff315da0),
  ),
};

/// Framing for a bundled illustration. The app aligns the anchor to the avatar center.
class BirdPortrait {
  const BirdPortrait(
    this.asset,
    this.headCenter,
    this.widthScale,
    this.aspectRatio,
  );

  final String asset;

  /// Bird-head anchor in normalized source coordinates, measured from the top left.
  final Offset headCenter;

  /// Displayed image width as a multiple of the avatar diameter.
  final double widthScale;

  /// Source width divided by source height, including transparent margins.
  final double aspectRatio;
}

/// A licensed iNaturalist reference loaded on demand in the record detail sheet.
class BirdPhoto {
  const BirdPhoto(this.id, this.author, {this.extension = 'jpg'});

  static const license = 'CC BY 4.0';
  static const licenseUrl = 'https://creativecommons.org/licenses/by/4.0/';

  final int id;
  final String author;
  final String extension;

  String get source => 'https://www.inaturalist.org/photos/$id';
  String get url =>
      'https://inaturalist-open-data.s3.amazonaws.com/photos/$id/large.$extension';
}
