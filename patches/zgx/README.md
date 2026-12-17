# Zeron's local ZGX framework fork

The app's Cargo patch currently uses the local repository at
`/var/home/roan/Documents/zgx`. `zeron-fork.bundle` preserves the exact fork
commits, including their signatures, so the revisions referenced by
`apps/zgx/Cargo.toml` are recoverable from this repository.

The bundle contains 7 commits after upstream's pin
`72036e0f9f52f0042011cc0a363ab40b304dac0c`. Its tip is
`8850d178f8ec9df464500481d0c5da45f3fee09e`: the existing collection and
conversion-cache fixes plus the Wayland empty-frame pacing fix and its
native regression probe. Forced collections now adjust only active script deadlines.
This directory includes the ZGX MIT license.

To recover the fork into a local clone of https://github.com/zeronsh/zgx:

```sh
git -C /var/home/roan/Documents/zgx fetch https://github.com/zeronsh/zgx 72036e0f9f52f0042011cc0a363ab40b304dac0c
git -C /var/home/roan/Documents/zgx bundle verify /absolute/path/to/zeron/patches/zgx/zeron-fork.bundle
git -C /var/home/roan/Documents/zgx fetch /absolute/path/to/zeron/patches/zgx/zeron-fork.bundle refs/heads/zeron-update-0332
```

Fetching imports the pinned commit without changing the local checkout or
its branches. For another filesystem location, change the five Cargo patch
URLs and regenerate `apps/zgx/Cargo.lock` to match. The fork updater remains
`scripts/sync-zgx-fork.py`.

The pacing fix preserves a granted presentation when a frame paints nothing;
without a surface commit, Wayland provides no new frame callback. Waiting
for the existing refresh timer prevents immediate redraw requests from
spinning the UI thread. The native regression probe and its recorded
validation are in commit `76efa406036f`.
