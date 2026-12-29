# Perch app icon

Bird artwork: Google Noto Emoji, U+1F426.

Copyright 2013 Google, Inc. All Rights Reserved.
Licensed under the Apache License, Version 2.0. See LICENSE-noto.txt.

Repository: https://github.com/googlefonts/noto-emoji
Revision: 99701e07d3d1fe1bdbcdb14964547f0fd592966f
Asset: 2D/png/512/emoji_u1f426.png (stored unchanged as noto-bird.png).
Artwork license notice: 2D/svg/LICENSE.
The upstream README states that image resources use Apache 2.0; the root
and fonts-directory SIL Open Font License applies to font software.

Perch's scripts/make-icon.swift scales the bird and adds a pale sage rounded background
when producing the macOS icon sizes. The original bird PNG is unchanged.
The README logo uses this same original bird PNG under the license above.

## Model limits

`model-limits.json` is a reduced snapshot of the public [models.dev catalog](https://github.com/anomalyco/models.dev/tree/f486d5ad0c3f9517624b90581d8a234dac31b086), distributed under `LICENSE-models-dev.txt`. Regenerate it with `python3 scripts/update-model-limits.py <models.dev-source.tar.gz>`. Endpoint keys are stored as SHA-256 hashes and template endpoints with unresolved variables are omitted; the app never contacts the catalog service.
