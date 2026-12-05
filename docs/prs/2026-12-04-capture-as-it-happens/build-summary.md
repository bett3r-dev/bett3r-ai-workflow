---
work_item: 2026-12-04-capture-as-it-happens
plugin: bett3r-ai-workflow@0.119.0
base: 0dbe2b3a82282410bd9423bc73aa206883b32dd2
slices:
  - id: 1
    name: "TRACER BULLET — the hook wakes a detached worker and returns at once, proven on a live session"
    origin: plan
    mode: sequential
    modeReason: pool=0
    commit: 9b7212bdcd2e6e7ec9f772db30bea2a003b4e7af
    passed: true
    attempts: 1
    fixRounds: [{ cause: oracle-wrong, executor: fresh }]
    verifier: pass
    redBeforeGreen: true
    postDesignDecisions: [D2, D3, D4, D5, D6, D15]
  - id: 2
    name: "A turn is captured by default, in the organisation's repositories only, with secrets masked"
    origin: plan
    mode: sequential
    modeReason: pool=0
    commit: f48bf7ee252be61b6324dffca7cd79c846dc635d
    passed: true
    attempts: 1
    fixRounds: [{ cause: oracle-wrong, executor: fresh }]
    verifier: pass
    redBeforeGreen: true
    postDesignDecisions: [D7, D8, D9, D10]
  - id: 3
    name: "One segment per branch, each under 1 MiB"
    origin: plan
    mode: sequential
    modeReason: pool=0
    commit: 9ae85ad4f49d16ee58419a8964de21dc0733372e
    passed: true
    attempts: 1
    fixRounds: [{ cause: oracle-wrong, executor: fresh }, { cause: invariant, executor: fresh }]
    verifier: pass
    redBeforeGreen: true
    postDesignDecisions: [D11, D12, D13, D14]
  - id: 4
    name: "Subagents are captured as threads of the same conversation"
    origin: plan
    mode: sequential
    modeReason: pool=0
    commit: 1fe124a81a124c4cecd5c194977f9b93be420a14
    passed: true
    attempts: 1
    fixRounds: [{ cause: design-silent, executor: fresh }, { cause: oracle-wrong, executor: fresh }]
    verifier: pass
    redBeforeGreen: true
    postDesignDecisions: [D16, D17]
  - id: 5
    name: "Nothing is lost and nothing blocks"
    origin: plan
    mode: sequential
    modeReason: pool=0
    commit: 358a0aaa36427abb420547ce43ac306c57550348
    passed: true
    attempts: 1
    fixRounds: [{ cause: oracle-wrong, executor: fresh }]
    verifier: pass
    redBeforeGreen: true
    postDesignDecisions: [D18, D19, D20]
  - id: 6
    name: "One line when capture is failing, and the conversation before a clear is linked"
    origin: plan
    mode: null
    modeReason: null
    commit: null
    passed: false
    attempts: 0
    fixRounds: []
    verifier: null
    redBeforeGreen: null
    postDesignDecisions: []
---
## What shipped

Second run (2026-12-05, same settings, targeted slices 4 and 5): first a root-cause fix outside the plan, 9d0f807, replaced slice 1's load-sensitive 500 ms hook bound with an order criterion and a stand-in control (D15, two fix rounds, both oracle-wrong). Slices 4 and 5 then committed (fix rounds: design-silent, oracle-wrong; oracle-wrong). Slice 6 is held by the coordinator: it carries the fork question (D4), which waits for the owner. Open follow-ups: D18's [doc] slice-5 wording, D20's 50 MB grant case and what "can never be prepared" covers.

First run:

This run (attended, depth full, executor gate scoped, sequential: D1) committed slices 1-3 and yielded at the default slice budget of 3; slices 4-6 remain `passes: false` for the next /build dispatch. Every slice ran on opus with both gates, and each needed fix rounds (4 in all, all fresh executors): three `oracle-wrong` (an unpinned detach, chunking tests dropped with the old ask, a HEAD line pinned to the wrong branch) and one `invariant` (the size fit replacing identity fields). Each round was a missing or wrong test over a real clause, so the recurring cause is the first-pass oracle under-pinning what the code does.

Slice 1's live oracle ran on Claude Code 2.1.337 through orca with a scratch config dir: the session-end worker outlives the session, SubagentStop names the subagent's transcript, /clear and resume behave as the design read. A fork does not: it copies the parent's lines under the fork's session id (D4), so the design's line rule would capture a fork twice. The build's default, recorded in D4 and added to slice 6's scenarios, is that a fork follows its parent and its copied lines are not sent again; the owner may rule otherwise.

Carry-forward: since slice 2 the send lives in capture() in plugins/bett3r-ai-workflow/hooks/blueprint-capture.py, not the worker the plan's touches name (D13). The 500 ms hook bound flaked twice under load (D6, D14). Slice names 4-6 are in .work/slices.yaml.
