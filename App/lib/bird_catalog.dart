import 'package:flutter/material.dart';

part 'deployment_species.g.dart';
part 'bird_portraits.g.dart';
part 'bird_presentations.g.dart';
part 'bird_species_replacements.dart';

/// Map the current model's raw output slots to species for display.
final deploymentSpecies = List<BirdSpecies>.unmodifiable([
  for (final (index, bird) in _firmwareSpecies.indexed)
    _speciesReplacements[index] ?? bird,
]);

/// A stable species identity from the frame's deployment catalog.
class BirdSpecies {
  const BirdSpecies(
    this.deploymentIndex,
    this.label,
    this.scientificName,
    this.englishName,
  ) : _portraitOverride = null,
      _presentationOverride = null;

  const BirdSpecies._withAssets(
    this.deploymentIndex,
    this.label,
    this.scientificName,
    this.englishName,
    this._portraitOverride,
    this._presentationOverride,
  );

  final int deploymentIndex;
  final String label;
  final String scientificName;
  final String englishName;
  final BirdPortrait? _portraitOverride;
  final _BirdPresentation? _presentationOverride;

  @override
  bool operator ==(Object other) =>
      other is BirdSpecies && deploymentIndex == other.deploymentIndex;

  @override
  int get hashCode => deploymentIndex.hashCode;
}

extension BirdPresentation on BirdSpecies {
  _BirdPresentation? get _presentation =>
      _presentationOverride ?? _presentations[deploymentIndex];

  BirdPortrait? get portrait =>
      _portraitOverride ?? _bundledBirdPortraits[deploymentIndex];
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
    this.photos,
    this.tint,
    this.markerColor,
  );

  final int? dongniaoId;
  final List<BirdPhoto> photos;
  final Color? tint;
  final Color? markerColor;
}

// 全体鸟种的参考照片、百科和主题颜色在生成目录中，离线简图在 bird_portraits.g.dart 中。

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
  const BirdPhoto(
    this.id,
    this.author, {
    this.extension = 'jpg',
    this.license = 'CC BY 4.0',
    this.licenseUrl = 'https://creativecommons.org/licenses/by/4.0/',
  });

  final int id;
  final String author;
  final String extension;
  final String license;
  final String licenseUrl;

  String get source => 'https://www.inaturalist.org/photos/$id';
  String get url =>
      'https://inaturalist-open-data.s3.amazonaws.com/photos/$id/large.$extension';
}
