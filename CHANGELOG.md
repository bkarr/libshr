# Changelog

What changes for programs that use libshr. The section of a version is the
text of its GitHub release (see `docs/RELEASING.md`). For versions up to
0.20.1 see the git history and "Changes to shared_q since 0.17.3" in
`README.md`.

## Unreleased

## 0.21.0 (2026-12-23)

**Queues must be created again, and every program that uses a queue rebuilt**:
the memory layout of queues has changed (version 4), and queues made by an
earlier version are refused. Maps and skiplists are not affected.

- **Fixed: a process killed in the middle of a queue call** could leave an item
  that no remove could reach, a wrong `shr_q_count`, or room that no add could
  use, and enough of them blocked the queue for good. Events could be stranded
  in the same way. The queue now keeps working, with its count, order and room
  intact. An item the killed process had already taken is lost with it, and a
  call waiting on the queue may take up to a second to notice what it left.
- The queue is about 7% slower than 0.20.1 in its stress harness.
- `shrq_harness/shrq_killtest` is new: it kills processes in the middle of
  queue calls and checks what they leave.
