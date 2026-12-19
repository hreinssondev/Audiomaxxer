# App Store assets

- `screenshot-1…5.jpg`: the 6.9" iPhone screenshots (1290×2796), in listing order (0.2.0, retaken for build 5;
  the user dropped the Load saved list and the Your setups page). Taken on the iPhone with the
  debug launch flags (`-- -demoStatus` alone, then with `-openLayerPicker`, `-showGraphic`,
  `-showAutoEq`, `-openGuardInfo`; `-openLoadSaved` and `-openOutputs` also exist), captured ~2.3 s after launch (before the status text starts to slide),
  then scaled up (`sips -z 2796 1290`). Uploaded for en-GB and no.
- `header-3840x1646` and `header-5244x2950` (`.png`, `.jpg`): the product page header, in both sizes App Store Connect lists. Made from `header.html` (`?w=…&h=…` sets the size):
  ```
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --hide-scrollbars \
    --force-device-scale-factor=1 --window-size=5244,2950 --screenshot=header.png "file://$PWD/header.html?w=5244&h=2950"
  ```
- `search-3840x1646` and `search-5244x2950`: the search-results asset, one large phone
  (`header.html?w=…&h=…&layout=search`).
