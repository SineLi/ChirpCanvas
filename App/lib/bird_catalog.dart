import 'package:flutter/material.dart';

/// The four species used to demonstrate the record and distribution views.
enum Bird {
  bulbul(
    '白头鹎',
    'Pycnonotus sinensis',
    BirdPortrait('assets/demo/bulbul.png', Offset(0.66, 0.38), 1.35, 192 / 175),
    [
      BirdPhoto(329427285, 'Kalvin Chan'),
      BirdPhoto(426347288, 'Jiao Sun (孙娇)'),
    ],
    Color(0xffe3ebd5),
    Color(0xff19624b),
  ),
  redWhiskered(
    '红耳鹎',
    'Pycnonotus jocosus',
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
  whiteEye(
    '暗绿绣眼鸟',
    'Zosterops simplex',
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
  kingfisher(
    '普通翠鸟',
    'Alcedo atthis',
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
  );

  const Bird(
    this.label,
    this.scientificName,
    this.portrait,
    this.photos,
    this.tint,
    this.markerColor,
  );

  final String label;
  final String scientificName;
  final BirdPortrait portrait;
  final List<BirdPhoto> photos;
  final Color tint;
  final Color markerColor;
}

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
