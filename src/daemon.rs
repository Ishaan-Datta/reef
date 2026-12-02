//! Persistent bash coprocess daemon for `reef persist full`.
//!
//! Architecture:
//!   - `start()` spawns a detached daemon process (`reef daemon _serve`).
//!   - `exec()` sends a command and the caller's environment and directory,
//!     then receives the changes made by the command and its exit code.
//!   - `stop()` sends a shutdown signal via the socket.
//!   - `status()` checks if the daemon is alive by pinging the socket.
//!
//! The daemon runs single-threaded — one command at a time, matching
//! interactive shell semantics. Zero external dependencies.

use std::fmt::Write as _;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::{fs, process};

use crate::env_diff::{self, EnvSnapshot};
use crate::passthrough::{bash_exit_code, shell_escape_for_bash};

/// Null-delimited sentinel markers used in the bash protocol.
/// These cannot occur in environment values or directory names.
const ENV_SENTINEL: &str = "\0__REEF_DAEMON_ENV__\0";
const CWD_SENTINEL: &str = "\0__REEF_DAEMON_CWD__\0";
const EXIT_SENTINEL: &str = "\0__REEF_DAEMON_EXIT__\0";
const DONE_SENTINEL: &str = "\0__REEF_DAEMON_DONE__\0\n";

// The high bit distinguishes exec requests from ping and shutdown. Older
// daemons reject the resulting length instead of treating the payload as Bash.
const EXEC_REQUEST: u32 = 1 << 31;
const MAX_REQUEST_LEN: u32 = 16 * 1024 * 1024;
type ShellState = EnvSnapshot<Vec<u8>>;

/// Magic command sent by `stop()` to shut down the daemon.
const SHUTDOWN_CMD: &str = "__REEF_SHUTDOWN__";

/// Magic command sent by `status()` to check if the daemon is alive.
const PING_CMD: &str = "__REEF_PING__";
const PONG_RESPONSE: &[u8] = b"__REEF_PONG__\n";

// -----------------------------------------------------------------------
// Client API (called by `reef daemon exec/stop/status`)
// -----------------------------------------------------------------------

/// Send a command to the daemon and print results.
/// Returns the command's exit code.
#[must_use]
pub fn exec(socket_path: &str, command: &str) -> i32 {
    exec_with_127_output(socket_path, command, false)
}

/// Send a command and optionally display its output and sync state on status 127.
#[must_use]
pub fn exec_with_127_output(socket_path: &str, command: &str, keep_127_output: bool) -> i32 {
    let request = match build_exec_request(command) {
        Ok(request) => request,
        Err(e) => {
            eprintln!("reef daemon: could not capture shell state: {e}");
            return 1;
        }
    };
    let mut stream = match UnixStream::connect(socket_path) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("reef daemon: failed to connect: {e}");
            eprintln!("reef daemon: is the daemon running? try: reef persist full");
            return 1;
        }
    };

    if let Err(e) = write_request(&mut stream, &request, EXEC_REQUEST) {
        eprintln!("reef daemon: failed to send request: {e}");
        return 1;
    }

    let mut response = Vec::with_capacity(4096);
    if let Err(e) = stream.read_to_end(&mut response) {
        eprintln!("reef daemon: read error: {e}");
        return 1;
    }

    let Some((changes, code)) = split_at_sentinel(&response, EXIT_SENTINEL) else {
        eprintln!("reef daemon: no response; try running reef persist off, then reef persist full");
        return 1;
    };
    let exit_code = std::str::from_utf8(code)
        .ok()
        .and_then(|code| code.parse().ok())
        .unwrap_or(1);
    if exit_code != 127 || keep_127_output {
        let _ = io::stdout().lock().write_all(changes);
    }
    exit_code
}

/// Tell the daemon to shut down.
pub fn stop(socket_path: &str) {
    if let Ok(mut stream) = UnixStream::connect(socket_path) {
        let _ = write_request(&mut stream, SHUTDOWN_CMD.as_bytes(), 0);
    }
    // Clean up socket file
    let _ = fs::remove_file(socket_path);
}

/// Check if the daemon is running and responsive.
#[must_use]
pub fn status(socket_path: &str) -> bool {
    let Ok(mut stream) = UnixStream::connect(socket_path) else {
        return false;
    };

    if write_request(&mut stream, PING_CMD.as_bytes(), 0).is_err() {
        return false;
    }

    let mut pong = [0; PONG_RESPONSE.len()];
    stream.read_exact(&mut pong).is_ok() && pong == PONG_RESPONSE
}

fn write_request(stream: &mut UnixStream, payload: &[u8], flags: u32) -> io::Result<()> {
    let len = u32::try_from(payload.len())
        .ok()
        .filter(|&len| len <= MAX_REQUEST_LEN)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "request exceeds 16 MiB"))?;
    stream.write_all(&(len | flags).to_le_bytes())?;
    stream.write_all(payload)
}

/// The exec payload is command\0cwd\0 followed by NAME=value\0 entries.
fn build_exec_request(command: &str) -> io::Result<Vec<u8>> {
    let physical_cwd = std::env::current_dir()?;
    // Fish keeps the logical path when entering a directory through a symlink.
    let cwd = std::env::var_os("PWD")
        .map(PathBuf::from)
        .filter(|pwd| {
            pwd.is_absolute()
                && (*pwd == physical_cwd || fs::canonicalize(pwd).is_ok_and(|p| p == physical_cwd))
        })
        .unwrap_or(physical_cwd);
    let mut payload = Vec::with_capacity(4096 + command.len());
    payload.extend_from_slice(command.as_bytes());
    payload.push(0);
    payload.extend_from_slice(cwd.as_os_str().as_bytes());
    payload.push(0);
    for (name, value) in std::env::vars_os() {
        payload.extend_from_slice(name.as_bytes());
        payload.push(b'=');
        payload.extend_from_slice(value.as_bytes());
        payload.push(0);
    }
    Ok(payload)
}

fn parse_exec_request(payload: &[u8]) -> Option<(ShellState, &str)> {
    let (command, rest) = split_at_sentinel(payload, "\0")?;
    let (cwd, env) = split_at_sentinel(rest, "\0")?;
    if !cwd.starts_with(b"/") {
        return None;
    }
    Some((
        parse_shell_state(env, cwd),
        std::str::from_utf8(command).ok()?,
    ))
}

fn parse_shell_state(env: &[u8], cwd: &[u8]) -> ShellState {
    let vars = env_diff::parse_env_entries(env)
        .filter(|(name, _)| {
            // Fish can supply these even though Bash does not sync them back.
            !env_diff::should_skip_var(name)
                || matches!(*name, "COLUMNS" | "HOSTNAME" | "LINES" | "SHELL")
        })
        .map(|(name, value)| (name.to_owned(), value.to_vec()))
        .collect();
    ShellState::new(vars, cwd.to_vec())
}

// -----------------------------------------------------------------------
// Server (daemon process)
// -----------------------------------------------------------------------

/// Start the daemon: spawn a detached `reef daemon _serve` process.
pub fn start(socket_path: &str) {
    // Remove stale socket if it exists
    let _ = fs::remove_file(socket_path);

    let exe = match std::env::current_exe() {
        Ok(e) => e,
        Err(e) => {
            eprintln!("reef daemon: failed to find executable: {e}");
            process::exit(1);
        }
    };

    match Command::new(exe)
        .args(["daemon", "_serve", "--socket", socket_path])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::inherit())
        .spawn()
    {
        Ok(_) => {}
        Err(e) => {
            eprintln!("reef daemon: failed to spawn: {e}");
            process::exit(1);
        }
    }

    // Wait for socket to appear (up to 500ms)
    for _ in 0..50 {
        if std::path::Path::new(socket_path).exists() {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }

    eprintln!("reef daemon: timed out waiting for socket");
}

/// Main daemon loop: spawn bash, accept connections, proxy commands.
/// Called by `reef daemon _serve` (internal, not user-facing).
///
/// # Panics
///
/// Panics if `bash.stdin` or `bash.stdout` cannot be taken after spawning
/// with `Stdio::piped()`. This is infallible in practice — `take()` only
/// returns `None` if called twice, and we call it exactly once.
pub fn serve(socket_path: &str) {
    let listener = match UnixListener::bind(socket_path) {
        Ok(l) => l,
        Err(e) => {
            eprintln!("reef daemon: failed to bind socket: {e}");
            return;
        }
    };

    // Spawn persistent bash process
    let mut bash = match Command::new("bash")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .spawn()
    {
        Ok(p) => p,
        Err(e) => {
            eprintln!("reef daemon: failed to spawn bash: {e}");
            let _ = fs::remove_file(socket_path);
            return;
        }
    };

    let bash_stdin = bash.stdin.take().expect("stdin was set to piped");
    let bash_stdout = bash.stdout.take().expect("stdout was set to piped");

    let mut writer = io::BufWriter::new(bash_stdin);
    let mut reader = BufReader::new(bash_stdout);
    let mut state = None;

    for stream in listener.incoming() {
        let Ok(mut stream) = stream else {
            continue;
        };

        // Read the flagged length and then the request payload.
        let mut len_buf = [0u8; 4];
        if stream.read_exact(&mut len_buf).is_err() {
            continue;
        }
        let header = u32::from_le_bytes(len_buf);
        let len = header & !EXEC_REQUEST;
        if len > MAX_REQUEST_LEN {
            continue;
        }

        let mut payload = vec![0u8; len as usize];
        if stream.read_exact(&mut payload).is_err() {
            continue;
        }

        if header & EXEC_REQUEST == 0 {
            match payload.as_slice() {
                bytes if bytes == SHUTDOWN_CMD.as_bytes() => {
                    let _ = bash.kill();
                    let _ = bash.wait();
                    let _ = fs::remove_file(socket_path);
                    return;
                }
                bytes if bytes == PING_CMD.as_bytes() => {
                    let _ = stream.write_all(PONG_RESPONSE);
                }
                _ => (),
            }
            continue;
        }

        let Some((requested, command)) = parse_exec_request(&payload) else {
            continue;
        };
        match run_request(&mut writer, &mut reader, &mut state, &requested, command) {
            Ok((changes, code)) => {
                let _ = write!(stream, "{changes}{EXIT_SENTINEL}{code}");
            }
            Err(e) => {
                if !matches!(
                    e.kind(),
                    io::ErrorKind::UnexpectedEof | io::ErrorKind::BrokenPipe
                ) {
                    eprintln!("reef daemon: could not read Bash state: {e}");
                    let _ = bash.kill();
                }
                drop(writer);
                let code = bash.wait().map_or(1, bash_exit_code);
                let _ = fs::remove_file(socket_path);
                let _ = write!(stream, "{EXIT_SENTINEL}{code}");
                return;
            }
        }
    }
}

fn run_request(
    writer: &mut impl Write,
    reader: &mut impl BufRead,
    state: &mut Option<ShellState>,
    requested: &ShellState,
    command: &str,
) -> io::Result<(String, i32)> {
    let mut before = match state.take() {
        Some(state) => state,
        None => run_bash(writer, reader, "\\builtin true")?.0,
    };
    let sync = build_sync_script(&before, requested);
    if !sync.is_empty() {
        let (synced, code) = run_bash(writer, reader, &sync)?;
        if code != 0 {
            *state = Some(synced);
            return Ok((String::new(), code));
        }
        before = synced;
    }

    let command = format!("\\builtin eval {} >&2", shell_escape_for_bash(command));
    let (after, code) = run_bash(writer, reader, &command)?;
    let changes = before.diff(&after);
    *state = Some(after);
    Ok((changes, code))
}

fn build_sync_script(before: &ShellState, requested: &ShellState) -> String {
    let mut script = String::new();
    if before.cwd() != requested.cwd() {
        let _ = writeln!(
            script,
            "\\builtin cd -- {} >/dev/null &&",
            quote_bytes_for_bash(requested.cwd())
        );
    }
    for name in before.vars().keys() {
        if !requested.vars().contains_key(name) {
            let _ = writeln!(script, "\\builtin unset -v {name} &&");
        }
    }
    for (name, value) in requested.vars() {
        if before.vars().get(name) != Some(value) {
            let _ = writeln!(
                script,
                "\\builtin export {name}={} &&",
                quote_bytes_for_bash(value)
            );
        }
    }
    if !script.is_empty() {
        script.push_str("\\builtin true");
    }
    script
}

fn quote_bytes_for_bash(bytes: &[u8]) -> String {
    if let Ok(value) = std::str::from_utf8(bytes) {
        return shell_escape_for_bash(value);
    }
    let mut quoted = String::with_capacity(bytes.len() * 4 + 3);
    quoted.push_str("$'");
    for byte in bytes {
        let _ = write!(quoted, "\\x{byte:02x}");
    }
    quoted.push('\'');
    quoted
}

fn run_bash(
    writer: &mut impl Write,
    reader: &mut impl BufRead,
    script: &str,
) -> io::Result<(ShellState, i32)> {
    // Use builtins and the default system path for the snapshot even if the
    // user's command changes PATH or defines an alias or function named env.
    const SNAPSHOT: &str = r#"\builtin printf '\0__REEF_DAEMON_EXIT__\0%d\0__REEF_DAEMON_ENV__\0' "$?"
\builtin command -p env -0 || \builtin exit 1
\builtin printf '\0__REEF_DAEMON_CWD__\0'
\builtin pwd -L || \builtin exit 1
\builtin printf '\0__REEF_DAEMON_DONE__\0\n'"#;
    writeln!(writer, "{script}\n{SNAPSHOT}")?;
    writer.flush()?;

    let mut response = Vec::with_capacity(4096);
    loop {
        if reader.read_until(b'\n', &mut response)? == 0 {
            let _ = io::stderr().write_all(&response);
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        if response.ends_with(DONE_SENTINEL.as_bytes()) {
            break;
        }
    }
    parse_bash_snapshot(&response)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "invalid Bash snapshot"))
}

fn parse_bash_snapshot(response: &[u8]) -> Option<(ShellState, i32)> {
    let (output, rest) = split_at_sentinel(response, EXIT_SENTINEL)?;
    io::stderr().write_all(output).ok();
    let (code, rest) = split_at_sentinel(rest, ENV_SENTINEL)?;
    let code = std::str::from_utf8(code).ok()?.parse().ok()?;
    let (env, rest) = split_at_sentinel(rest, CWD_SENTINEL)?;
    let (cwd, _) = split_at_sentinel(rest, DONE_SENTINEL)?;
    Some((parse_shell_state(env, cwd.strip_suffix(b"\n")?), code))
}

fn split_at_sentinel<'a>(data: &'a [u8], sentinel: &str) -> Option<(&'a [u8], &'a [u8])> {
    let position = data
        .windows(sentinel.len())
        .position(|w| w == sentinel.as_bytes())?;
    Some((&data[..position], &data[position + sentinel.len()..]))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exec_request_preserves_raw_environment_and_directory() {
        let (state, command) =
            parse_exec_request(b"true\0/tmp/bytes \xff\0EMPTY=\0VAR=a=\n\xff\0").unwrap();
        assert_eq!(command, "true");
        assert_eq!(state.cwd(), b"/tmp/bytes \xff");
        assert_eq!(state.vars()["EMPTY"], b"");
        assert_eq!(state.vars()["VAR"], b"a=\n\xff");
    }

    #[test]
    fn bash_snapshot_preserves_directory_whitespace_and_status() {
        let response = format!(
            "{EXIT_SENTINEL}42{ENV_SENTINEL}VAR=a\0{CWD_SENTINEL}/tmp/space \n\n{DONE_SENTINEL}"
        );
        let (state, code) = parse_bash_snapshot(response.as_bytes()).unwrap();
        assert_eq!(code, 42);
        assert_eq!(state.cwd(), b"/tmp/space \n");
        assert_eq!(state.vars()["VAR"], b"a");
    }
}
