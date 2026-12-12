part of 'bird_catalog.dart';

// New outputs in BirdSet run_b0_swap256_20261211. Both model labels for
// the parrotbill resolve to the same display species.
const _speciesReplacements = <int, BirdSpecies>{
  52: BirdSpecies._withAssets(
    52,
    '喜鹊',
    'Pica serica',
    'Oriental Magpie',
    // Artworks/pixel-concepts/pica-serica-pixel-concept-v2.png
    BirdPortrait(
      'assets/birds/pica-serica.webp',
      Offset(0.74, 0.24),
      1.8,
      191 / 256,
    ),
    _BirdPresentation(
      10868,
      [
        BirdPhoto(
          456962823,
          'Zinogre',
          license: 'CC BY-SA 4.0',
          licenseUrl: 'https://creativecommons.org/licenses/by-sa/4.0/',
        ),
      ],
      null,
      null,
    ),
  ),
  54: BirdSpecies._withAssets(
    54,
    '红头长尾山雀',
    'Aegithalos concinnus',
    'Black-throated Bushtit',
    // Artworks/pixel-concepts/aegithalos-concinnus-pixel-concept-v3.png
    BirdPortrait(
      'assets/birds/aegithalos-concinnus.webp',
      Offset(0.68, 0.40),
      1.35,
      256 / 234,
    ),
    _BirdPresentation(
      7488,
      [
        BirdPhoto(
          689531188,
          '葉子',
          license: 'CC0 1.0',
          licenseUrl: 'https://creativecommons.org/publicdomain/zero/1.0/',
        ),
      ],
      null,
      null,
    ),
  ),
  186: BirdSpecies._withAssets(
    186,
    '鹊鸲',
    'Copsychus saularis',
    'Oriental Magpie-Robin',
    // Artworks/pixel-concepts/copsychus-saularis-pixel-concept-v2.png
    BirdPortrait(
      'assets/birds/copsychus-saularis.webp',
      Offset(0.68, 0.26),
      1.7,
      191 / 256,
    ),
    _BirdPresentation(
      8835,
      [BirdPhoto(78846863, 'carbenoid', extension: 'jpeg')],
      null,
      null,
    ),
  ),
  191: _vinousThroatedParrotbill,
  205: _vinousThroatedParrotbill,
  221: BirdSpecies._withAssets(
    221,
    '星头啄木鸟',
    'Yungipicus canicapillus',
    'Grey-capped Pygmy Woodpecker',
    // Artworks/pixel-concepts/yungipicus-canicapillus-pixel-concept-v4.png
    BirdPortrait(
      'assets/birds/yungipicus-canicapillus.webp',
      Offset(0.65, 0.37),
      1.4,
      256 / 234,
    ),
    _BirdPresentation(3776, [BirdPhoto(598722102, '祐')], null, null),
  ),
};

const _vinousThroatedParrotbill = BirdSpecies._withAssets(
  205,
  '棕头鸦雀',
  'Suthora webbiana',
  'Vinous-throated Parrotbill',
  // Artworks/pixel-concepts/suthora-webbiana-pixel-concept-v2.png
  BirdPortrait(
    'assets/birds/suthora-webbiana.webp',
    Offset(0.67, 0.37),
    1.35,
    256 / 234,
  ),
  _BirdPresentation(
    8182,
    [
      BirdPhoto(
        337388476,
        'Papa Millo',
        license: 'CC BY-SA 4.0',
        licenseUrl: 'https://creativecommons.org/licenses/by-sa/4.0/',
      ),
    ],
    null,
    null,
  ),
);
