# Macteinance

## This app is a fully AI-coded app which I created to experiment with harnesses/skills/models/etc. You can use it (I do) but I won't take any kind of responsibility for it

A small, fully local macOS app for keeping a Mac tidy.

<p>
  <img src="Screenshots/overview.png" width="49%" alt="Overview">
  <img src="Screenshots/disk-usage.png" width="49%" alt="Disk Usage">
  <img src="Screenshots/clean-up.png" width="49%" alt="Clean Up">
  <img src="Screenshots/worktrees.png" width="49%" alt="Worktrees">
</p>

## Features

- **Disk Usage**: a treemap of where space goes, with drill-down and Move to Trash.
- **Clean Up**: deletes caches, logs and developer leftovers that are safe to remove.
- **Updates**: macOS, App Store, Homebrew, npm and pnpm updates in one list.
- **Worktrees**: every git worktree with its size and status; select and delete.

## Build and install

Requires macOS 26 and Xcode 26.

```sh
make install
```

This builds `Macteinance.app` and copies it to `/Applications`. Use `make run` to try it without installing.
