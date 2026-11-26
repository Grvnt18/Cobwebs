# Third-party faces

## Shipped here

`SimpleNotifications.js` and `LittleBattery.js` are by **cbnathanael**, from
[OlleeTasker](https://github.com/cbnathanael/OlleeTasker), released under
**CC0 1.0 Universal** (`LICENSE.CC0`). CC0 is a public-domain dedication and
asks for nothing, including attribution — credited here regardless.

Both are unmodified. Cobwebs applies settings by rewriting named constants at
install time; the files on disk stay as published, so refreshing them from
upstream is a straight copy.

## Not shipped here

These are in the catalogue but **not** in this repository, and Cobwebs fetches
them from their own repositories when you install one:

| Face | Author | Repository |
| --- | --- | --- |
| Magic Eight Ball | cross3y3d | https://github.com/cross3y3d/MagicEightBall |
| Metronome Supreme | Elementarsatz | https://github.com/Elementarsatz/metronome_supreme |

Neither project states a licence. A public repository with no licence is still
"all rights reserved" — GitHub's terms let you view and fork it, not
redistribute it — so copying either into this repository would not be ours to
do. Installing one on your own watch is fine; shipping it is not.

If either author adds a permissive licence, they can move into `Faces/` and
`FaceSource.bundled`. `Catalogue.swift` holds short anchor strings from both
sources, which is what the settings patcher matches on.
