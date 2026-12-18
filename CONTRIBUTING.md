# Contributing

Thanks for helping. The project is early, so the roadmap in [PLAN.md](PLAN.md)
is the best guide to what's being worked on.

## Before you open a pull request

1. `make test` passes, and new behavior has tests. Core logic belongs in
   `Packages/PCBKit` so it can be tested without the app.
2. `make build` succeeds with no new warnings. The code builds in Swift 6
   language mode with complete concurrency checking.
3. UI changes pass `make selftest`, which renders every editor scenario to
   `build/selftest` and checks menus, Undo titles, routing, export and 3D
   dragging. Look at the images for the screens you touched.
4. Changes to a screen or sheet the iPhone and iPad show pass
   `make phonecheck`, which opens each one in the simulator on a finished
   board, taps through it, and fails when anything lies off the sides of the
   screen. The Mac's layouts don't fit a phone by themselves. Look at the
   screenshots in `build/phonecheck`; `PHONE=<simulator id>` picks a small
   iPhone or an iPad.
5. Router changes pass `make routebench`, which routes real boards from the
   AI evaluations (`Tools/routebench/Boards`) from scratch and expects every
   connection made with a clean design rule check. Note the times it prints
   before and after.
6. Changes to the design model keep old files readable. If the saved format
   has to change, bump `DesignArchive.formatVersion` and add a migration.
6. Every change to a design goes through a `DesignEdit`, so it can be undone
   and the rules it enforces (such as part locks) can't be bypassed.

## Code style

- Follow the style of the surrounding code.
- Lengths are `Length` (whole nanometers) and angles are `Angle`. Never pass
  raw `Double` millimeters through the model.
- Comments explain *why*, not *what*.

## Sign your commits

Contributions are accepted under the project's license (GPL-3.0-or-later) using
the [Developer Certificate of Origin](https://developercertificate.org). Sign
off each commit to certify you wrote it or have the right to submit it:

```sh
git commit -s
```
