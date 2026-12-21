# Development and testing

Use [the setup guide](docs/setup.md) for optional accounts. The automated suite uses local fixtures and requires no personal data.

## Run the checks

On an Apple silicon Mac with Xcode, an installed iPhone simulator and Python 3, run these commands from the repository root.

```sh
python3 -B -m unittest discover -s Scripts -p 'test_*.py'
Scripts/ci-simulator.sh
```

The helper starts a loopback fixture server on port 8765, chooses an installed iPhone, runs the shared Xcode scheme serially and stops the server. Set `SIMULATOR_ID` to a dedicated simulator UDID to choose the destination. The tests share fixture counters, WebKit state and an App Group queue. Use a test simulator with no personal accounts.

For one test class, use `Scripts/ci-simulator.sh -only-testing:PelicanReaderTests/LibraryFiltersTests`. The Python tests use fake device and signing responses.

### Simulator reliability in GitHub Actions

The app tests and UI tests run on independent macOS runners. Each waits for the simulator to boot and runs its suite serially. Xcode retries a failing test once in a fresh process. Check the job summary for intermittent failures even on green builds. A repeat failure fails the job.

If boot or XCTest initialization fails before any test starts, the runner can restart its simulator once. A compilation error or partial test run does not trigger a full suite retry. Local runs keep the default single attempt. To reproduce a flaky test locally, pass `-retry-tests-on-failure -test-iterations 2 -test-repetition-relaunch-enabled YES` alongside `-only-testing:` with the test identifier.

## Manual checks

- Add `-enable-test-fixtures` and `-library-test-id` followed by a fresh UUID as Debug launch arguments. Import a sample newsletter from Settings.
- Choose **Simulate offline**, save a link in the message and confirm it waits for connectivity. Choose **Simulate reconnect** and verify that the copy downloads. This switch controls the app’s connection state only.
- For a share test, run `python3 Scripts/fixture_server.py`, visit `http://127.0.0.1:8765/article` in the simulator’s Safari, share it to Pelican, then reopen the app.
- The public OpenAI and GitHub media checks are opt-in. Set the test-runner environment variables `PELICAN_LIVE_GIT_JS_TEST`, `PELICAN_LIVE_ANIMATION_TEST` and `PELICAN_LIVE_VIDEO_TEST` to `1` for those checks. For live sender favicon checks against The New York Times, ParentData, TLDR and The Code, set `PELICAN_LIVE_FAVICON_TEST=1`. The private corpus test is also excluded by default. Never publish its inputs, screenshots or results.

When reporting a problem, include the iOS and Xcode versions, steps to reproduce, expected behavior and actual behavior. Use fictional data or public URLs with tracking and account parameters removed.

## Before pushing

Install [Gitleaks](https://github.com/gitleaks/gitleaks) 8.30.1 on your PATH. In a fresh clone with the default Git hooks directory, run the following from the repository root.

```sh
install -m 755 .githooks/pre-push .git/hooks/pre-push
python3 Scripts/push_guard.py --ci
```

If you already use a pre-push hook or a custom hooks directory, integrate the guard into your existing hook and pass it Git’s ref updates on standard input. The guard also supports a local binary at `.git/tools/gitleaks`.

The hook scans the history reachable from each branch or tag being pushed, including intermediate commits, commit messages and annotated tags. It rejects private paths such as session journals, signing files and test results even when force-added. Missing scanners and incomplete history block the push. Fix the affected commits before retrying. Deleting a file in a later commit leaves the original in history.

Hooks are local to a checkout and can be bypassed. GitHub Actions repeats the checks after upload. Review your staged changes before committing, especially screenshots and other binary files. Automated checks cannot identify every secret or recognize all personal content.
