//! rafiboot_rt — single-thread WASI executor wiring for RafiBoot.
//!
//! Injected into the core crate (siboot `minis/` base) by
//! `ci/patch_executor.py` when — and only when — a transformed call
//! site references it. Do not edit the copy inside a build tree; edit
//! the master next to the patch script and let the patcher re-inject
//! (it refuses to overwrite a copy whose content differs).
//!
//! Why this module exists: rootshell runs a Wasm program on ONE
//! thread (wasm32-wasip1 has no thread support at all), and the port
//! manifest patcher (`ci/patch_wasm_port.py`) constrains tokio to
//! the wasm-supported features `sync, macros, io-util, rt, time` —
//! `rt-multi-thread` is gone from the graph, so every multi-thread
//! runtime construction in the upstream source is a compile error.
//! The swap follows the pattern barismd/BariStore proved in the same
//! host: one current-thread runtime, driven by `block_on`, with all
//! work cooperatively scheduled on that single thread.
//!
//! WAIT STRATEGY (rootshell) — the BariStore lesson, verified from
//! barismd/BariStore 1.2.3 `src/rt` (its hand-written single-thread
//! executor, ~450 lines across mod/io/time.rs): the executor's idle
//! wait in rootshell is the HOST SOCKET's recv-with-timeout — never
//! a bare WASI sleep. WebKit kills the web view behind a module that
//! sits in a WASI clock wait, and iOS suspends the host behind
//! Safari (the install session therefore needs rootshell's Location
//! Diary Mode to keep the process — and its sockets — alive; that
//! is an operational requirement, not something code can fix).
//! During long synchronous work (signing, hashing) BariStore calls
//! its host check-in every 50 ms; `check_in()` below is the same
//! hook for this core. `block_on` in this module is the seam where
//! a hand-written BariStore-pattern executor (recv-with-timeout
//! wait + check-in cadence) plugs in if the tokio current-thread
//! runtime's parking ever proves wrong in the real host; the
//! call-site transforms do not change either way.
//!
//! NETWORKING NOTE: vanilla wasip1 cannot create sockets at all
//! (wasi-libc sockets are wasip2-only). rootshell provides its own
//! HOST socket ABI (TCP/UDP/TLS/DNS; host fd table separate from
//! WASI fds; *_socket_socket / connect_host / send / recv /
//! tls_connect_host, errno returns, TCP_NODELAY on connect). The
//! tokio::net replacement — a separate round, inventoried by the
//! patcher as worklist — is an AsyncRead/AsyncWrite wrapper over
//! those host sockets driven by this executor, NOT std::net and
//! NOT wasi-sockets.
//!
//! Semantics that CHANGE versus the multi-thread original — read
//! before trusting a transformed call site:
//! * `spawn_blocking` here runs the closure SYNCHRONOUSLY on the
//!   executor thread at first poll. There is no blocking thread pool
//!   to offload to; a long closure stalls every other task for its
//!   duration. On wasip1 there is no alternative — but a closure
//!   that waits on another task's result would deadlock, exactly as
//!   it would on any single-thread executor.
//! * `new_runtime()` enables all drivers tokio can provide on this
//!   target (`enable_all` degrades to what the compiled features
//!   offer: the timer; there is no net/fs/process driver on wasip1).

use std::future::Future;
use std::marker::PhantomData;
use std::pin::Pin;
use std::task::{Context, Poll};

/// Build the single-thread runtime. Drop-in replacement for
/// `tokio::runtime::Runtime::new()` (which constructs a multi-thread
/// runtime and does not exist without the `rt-multi-thread`
/// feature): the return type is the same `tokio::runtime::Runtime`,
/// so `.block_on(...)` / `.handle()` call sites keep their shape.
pub fn new_runtime() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("rafiboot_rt: failed to build the current-thread tokio runtime")
}

/// Drive `future` to completion on a fresh single-thread runtime.
/// This is the BariStore-pattern entry point: one thread, one
/// `block_on`, everything else is cooperative async.
pub fn block_on<F>(future: F) -> F::Output
where
    F: Future,
{
    new_runtime().block_on(future)
}

/// Error type of the `spawn_blocking` shim's future. The shim runs
/// the closure inline and cannot fail the way a real blocking-pool
/// dispatch can (no pool shutdown, no panic capture), so this is
/// never constructed in practice; it exists so `.await.unwrap()` /
/// `.await.expect(...)` call sites keep compiling against a
/// `Result` output, exactly as with tokio's `JoinHandle`.
#[derive(Debug)]
pub struct SyncJoinError;

impl std::fmt::Display for SyncJoinError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "rafiboot_rt::spawn_blocking shim: inline execution cannot fail"
        )
    }
}

impl std::error::Error for SyncJoinError {}

/// Future returned by the `spawn_blocking` shim: runs the stored
/// closure synchronously on first poll and yields its return value.
pub struct SyncJoin<F, T>
where
    F: FnOnce() -> T,
{
    closure: Option<F>,
    _output: PhantomData<fn() -> T>,
}

impl<F, T> Future for SyncJoin<F, T>
where
    F: FnOnce() -> T,
{
    type Output = Result<T, SyncJoinError>;

    fn poll(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<Self::Output> {
        // SAFETY: the closure is never pin-projected — no Pin<&mut F>
        // is ever handed out — and it is taken out of the Option
        // exactly once, on the first poll, before being called. Its
        // address stability is never relied upon, so moving it here
        // cannot violate the pinning contract.
        let this = unsafe { self.get_unchecked_mut() };
        match this.closure.take() {
            Some(f) => Poll::Ready(Ok(f())),
            None => panic!("rafiboot_rt::SyncJoin polled after completion"),
        }
    }
}

/// Host keep-alive hook, BariStore-pattern: call during long
/// synchronous stretches (signing, hashing) so the host stays
/// responsive — BariStore's cadence is every 50 ms. In this portable
/// build it is a no-op marker; the rootshell host build maps it to
/// the host's check-in. It is deliberately cheap and infallible so
/// it can sit inside hot loops.
#[inline]
pub fn check_in() {}

/// Wait seam for `tokio::time::sleep` (patcher rule E5). Sleeps in
/// the ported core route through here — never through tokio::time
/// directly — so the wait strategy lives in exactly one place: in
/// the rootshell build this is where the wait rides the host
/// socket recv-with-timeout with the `check_in()` cadence (see the
/// module docs); this portable implementation delegates to
/// tokio's timer, which is what the off-device replicas exercise.
pub async fn sleep(dur: std::time::Duration) {
    tokio::time::sleep(dur).await
}

/// Wait seam for `tokio::time::sleep_until` (patcher rule E5);
/// same routing discipline as `sleep`.
pub async fn sleep_until(deadline: tokio::time::Instant) {
    tokio::time::sleep_until(deadline).await
}

/// Single-thread replacement for `tokio::task::spawn_blocking` /
/// `tokio::spawn_blocking`. The patcher rewrites those exact call
/// paths to this function. Unlike tokio's version it imposes no
/// `Send` bounds — there is no second thread for anything to be sent
/// to — and the closure runs on the executor thread (see the module
/// docs for the semantic difference).
pub fn spawn_blocking<F, T>(f: F) -> SyncJoin<F, T>
where
    F: FnOnce() -> T,
{
    SyncJoin {
        closure: Some(f),
        _output: PhantomData,
    }
}
