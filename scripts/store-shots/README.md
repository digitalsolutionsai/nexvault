# Store screenshots

These scripts make the App Store screenshots in `docs/appstore/{en,vi}/{iphone,ipad}`. They run on the Mac with Xcode.

- `app/integration_test/appstore_shots_test.dart`: the integration test. It wipes the app's data, onboards a fictional user, builds two demo workspaces and walks six screens in English and then Vietnamese.
- `orch.py`: a local helper the test talks to on `127.0.0.1:8765`. It runs two fictional peers (Hà, Tuan) through the `nv` CLI, so the workspaces have real members, history and a sync. It also takes a simulator screenshot when the test asks.
- `run.sh`: starts `orch.py` and the test on one simulator.
- `frame.py`: puts each raw shot under a caption on the green ground, at the App Store size.

## Steps

1. Create simulators just for this, because the test erases the app's data:
   - an iPhone with a 6.9" screen (raw shots are 1320×2868);
   - an iPad Pro 13" (2064×2752).

   Boot them. Don't use simulators that belong to other projects.
2. Build the `nv` CLI: `(cd core && cargo build --release --bin nv)`.
3. Run once per simulator:

   ```
   scripts/store-shots/run.sh <iphone-udid> iphone
   scripts/store-shots/run.sh <ipad-udid> ipad
   ```

   The raw shots land in `/tmp/nvshots/raw/<name>`; set `WORK` to change that folder. The last line printed is `EXIT=0` on success. The logs are `test-<name>.log` and `orch-<name>.log` in the same folder.
4. Frame the shots. This needs Pillow:

   ```
   scripts/store-shots/frame.py /tmp/nvshots/raw/iphone docs/appstore iphone
   scripts/store-shots/frame.py /tmp/nvshots/raw/ipad docs/appstore ipad
   ```

   App Store Connect requires the iPhone 6.3" slot (1206×2622); the 6.9" slot is optional. To make the 6.3" set, add the size: `frame.py <raw> <out> iphone 1206x2622`.

The captions are in `frame.py`. The screens and the demo data are in the test. All names, keys and passwords in the demo data are made up.
