# Run a local build against production

How to build Still on your Mac, point it at the live Hominem API (`https://api.ponti.io`), and prove a
change works there. Written for people and for coding agents.

## Read this first

You're touching **real data**. There's no staging account in this flow.

- A person signs in. Agents never type the email, the code, or any token.
- Only create things you named yourself (like `PR10 prod check`), and delete them when you're done.
- Get the account owner's OK before creating or deleting anything.
- Never attach test items to the owner's existing containers or collections.
- Check the title on the edit sheet **before** you change anything. Right after launch the list is still
  loading and rows move, so a tap can open someone's real item.
- Screenshots show the owner's whole library. A spare account avoids that.
- Erase the simulator afterwards so the session doesn't linger.

## Which build goes where

| Build | API | Needs Metro |
|-------|-----|-------------|
| Release | always `https://api.ponti.io` | no, JavaScript is bundled |
| Debug, no launch argument | `https://api.ponti.io` | yes (`just run`, port 8084) |
| Debug with `-StillAPIBase http://localhost:4040` | your local API | yes |

The switch is `baseURL()` in `ios/Still/StillBridge.swift`. Release ignores `-StillAPIBase`.
Use **Release** to check what users will actually get.

## Set up

Needs Xcode, Node 24 and CocoaPods.

```sh
just setup
```

Pick a simulator and keep its ID. On a Mac shared with other agents, lease one from the simulator pool
(the `ios-dev-supercharge` skill) instead of booting your own.

```sh
xcrun simctl list devices available
```

```sh
export UDID=<simulator-id>
```

## Build, install, launch

From the repo root:

```sh
xcodebuild -workspace ios/Still.xcworkspace -scheme Still -configuration Release -destination "id=$UDID" -derivedDataPath ios/build/sim-release build
```

```sh
xcrun simctl boot "$UDID" 2>/dev/null; xcrun simctl bootstatus "$UDID" -b
```

```sh
xcrun simctl install "$UDID" ios/build/sim-release/Build/Products/Release-iphonesimulator/Still.app
```

```sh
xcrun simctl launch "$UDID" io.ponti.still
```

```sh
open -a Simulator
```

For a test photo, add any image to the simulator's library:

```sh
xcrun simctl addmedia "$UDID" path/to/photo.jpg
```

Slimmed pool simulators have Photos switched off, and the picker says "Unable to Load Photos". Fix:

```sh
simslim on "$UDID" --except photos
```

On a physical iPhone, `scripts/deploy-ios.sh --configuration Release --launch` builds, installs and
launches on the paired phone.

## Sign in

The owner enters their email and the code from their inbox, on the simulator. Wait for the library to
finish loading before doing anything else.

## Watch the requests

You need `fly` access to the Hominem app.

```sh
fly logs -a hominem-api-eu
```

`http_request` lines (method, route, status) only show up when the `LOG_REQUESTS` secret is `true`.
Check with `fly secrets list -a hominem-api-eu`. Setting or unsetting it **redeploys production**, so
ask first. Log timestamps may not match your clock.

Signed out, every route under `/api/possessions` answers `401`, real or not. A `401` proves nothing about
whether a route exists. Only signed-in requests count.

## The photo check

Run these in order. Each one passes only if the screen **and** the log agree.

| Do this | Expect in the log |
|---------|-------------------|
| Add an item with a photo | `POST /api/possessions/upsert` 200, `POST /api/files/uploads` 200, `POST …/complete` 200, `POST …/:id/images` 201 |
| Swap the photo | upload, complete, attach, `GET …/images`, `DELETE …/images/:imageId` 200, and **no** `PATCH` |
| Wipe local data (below) and relaunch | the photo still shows, now downloaded from production |
| Remove the photo | `PATCH …/:id` 200, `GET …/images`, `DELETE …/images/:imageId` 200 |
| Go offline, add a photo, reconnect | nothing while offline and "1 change syncing…" on screen, then upload, complete, attach |
| Create a collection and add the item | `POST /api/collections` 200, `POST …/items` 201 |
| Delete the item and the collection | `DELETE /api/possessions/:id` 200, `DELETE /api/collections/:collectionId` 200 |

A `404` on `GET /api/possessions/categories` is expected: Hominem has no such route and Still shrugs it off.

### Wipe local data without signing out

The session lives in the Keychain, so this keeps you signed in and forces a fresh pull.

```sh
xcrun simctl terminate "$UDID" io.ponti.still
```

```sh
rm -rf "$(xcrun simctl get_app_container "$UDID" io.ponti.still data)/Library/Application Support/Still"
```

Check the path before you run it, and only do this on a simulator.

### Go offline for just the app

Don't turn off your Mac's network. Agents with the `argent` tools can use `network-conditions` with
`offline: true` and bundle `io.ponti.still` (restart the app first so it's instrumented). Restart the app
after going back online so the queue sends.

## Clean up

1. Delete your test items and collections in the app.
2. Confirm the item counts on Overview match what they were before.
3. Erase the simulator:

```sh
xcrun simctl shutdown "$UDID"
```

```sh
xcrun simctl erase "$UDID"
```

Hominem keeps the uploaded **file** after a photo is removed or its item is deleted (only the link goes),
so every test upload stays in storage until someone deletes it with `DELETE /api/files/:fileId`.
