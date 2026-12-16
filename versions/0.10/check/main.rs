//! Verify an exported SDK and load a trusted local Lua mode without a server.
mod probe;

use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::env;
use std::ffi::{OsStr, OsString};
use std::fs;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::process::{ChildStdin, ChildStdout, Command, ExitCode, Stdio};
use std::thread;
use std::time::{Duration, Instant};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;
const HOST: &str = "runtime/lua_host.lua";
const USAGE: &str = "Usage: smp-sdk-check [--lua PROGRAM] [--sdk DIRECTORY] MODE
Compile local Lua modules and check initialization, join and spawn.
Defaults to lua on PATH. Cargo runs use the SDK containing this package.
When running a standalone binary, pass --sdk DIRECTORY.";

fn verify(sdk: &Path) -> Result<Value> {
    let manifest: Value = serde_json::from_slice(&fs::read(sdk.join("manifest.json"))?)?;
    let files = manifest["files"]
        .as_object()
        .ok_or("Invalid SDK manifest")?;
    if !files.contains_key(HOST)
        || !manifest["version"].is_number()
        || !manifest["source_commit"].is_string()
    {
        return Err("Incomplete SDK manifest".into());
    }
    for (name, digest) in files {
        if !Path::new(name)
            .components()
            .all(|part| matches!(part, std::path::Component::Normal(_)))
        {
            return Err("Invalid SDK manifest path".into());
        }
        let path = sdk
            .join(name)
            .canonicalize()
            .map_err(|e| format!("SDK file {name}: {e}"))?;
        if !path.starts_with(sdk) {
            return Err("Invalid SDK manifest path".into());
        }
        let actual = format!("{:x}", Sha256::digest(fs::read(path)?));
        if digest.as_str() != Some(actual.as_str()) {
            return Err(format!("SDK file changed: {name}").into());
        }
    }
    Ok(manifest)
}

// Drain both pipes while the interpreter runs. The deadline covers blocked
// reads, mode initialization and shutdown, including a host that never replies.
fn run_lua<T: Send>(
    command: &mut Command,
    talk: impl FnOnce(ChildStdin, ChildStdout) -> Result<T> + Send,
) -> Result<T> {
    let mut child = command
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    let input = child.stdin.take().unwrap();
    let output = child.stdout.take().unwrap();
    let mut errors = child.stderr.take().unwrap();
    thread::scope(|scope| {
        let session = scope.spawn(move || talk(input, output));
        let diagnostics = scope.spawn(move || {
            let mut bytes = vec![];
            let _ = errors.by_ref().take(16384).read_to_end(&mut bytes);
            let _ = io::copy(&mut errors, &mut io::sink());
            String::from_utf8_lossy(&bytes).trim().to_owned()
        });
        let start = Instant::now();
        let status = loop {
            match child.try_wait() {
                Ok(Some(status)) => break status,
                Ok(None) if start.elapsed() < Duration::from_secs(10) => {
                    thread::sleep(Duration::from_millis(4))
                }
                result => {
                    let _ = child.kill();
                    let _ = child.wait();
                    result?;
                    return Err("Lua timed out after 10 seconds".into());
                }
            }
        };
        let result = session.join().unwrap();
        let error = diagnostics.join().unwrap();
        let value = result.map_err(|e| {
            if error.is_empty() {
                e.to_string()
            } else {
                format!("{e}: {error}")
            }
        })?;
        if !status.success() {
            return Err(format!("Lua exited with {status}: {error}").into());
        }
        Ok(value)
    })
}

/// Lua files of the mode folder and its subfolders, where modules may live
/// (`smp.loadModule("jobs/taxi")`). Hidden folders and build output are skipped.
fn lua_files(dir: &Path, out: &mut Vec<PathBuf>) -> Result<()> {
    for file in fs::read_dir(dir)? {
        let file = file?;
        let path = file.path();
        let name = file.file_name();
        let name = name.to_string_lossy();
        if file.file_type()?.is_dir() {
            if !name.starts_with('.') && name != "target" && name != "node_modules" {
                lua_files(&path, out)?;
            }
        } else if path
            .extension()
            .is_some_and(|ext| ext == "lua" || (cfg!(windows) && ext.eq_ignore_ascii_case("lua")))
        {
            out.push(path);
        }
    }
    Ok(())
}

fn check(sdk: &Path, mode: &Path, lua: &OsStr) -> Result<Value> {
    let sdk = sdk.canonicalize()?;
    let manifest = verify(&sdk)?;
    let mode = mode.canonicalize()?;
    let mut modules = vec![];
    lua_files(
        mode.parent().ok_or("Expected a Lua entry file")?,
        &mut modules,
    )?;
    modules.sort();
    for path in &modules {
        // Check lazy handlers too. Exit before Lua executes the file.
        let mut compiler = Command::new(lua);
        compiler
            .args(["-E", "-e", "assert(loadfile(arg[0],'t')); os.exit(0)", "--"])
            .arg(path);
        run_lua(&mut compiler, |_, mut out| {
            io::copy(&mut out, &mut io::sink())?;
            Ok(())
        })
        .map_err(|e| format!("{}: {e}", path.display()))?;
    }
    let mut host = Command::new(lua);
    host.arg("-E").arg(sdk.join(HOST)).arg(mode).arg("1000");
    let (features, spawn) = run_lua(&mut host, probe::run)?;
    Ok(json!({
        "sdk": manifest["version"],
        "source_commit": manifest["source_commit"],
        "compiled_modules": modules.len(),
        "features": features.split_whitespace().collect::<Vec<_>>(),
        "spawn": spawn,
        "scope": "Lua initialization, join and spawn with in-memory player data"
    }))
}

fn options() -> Result<Option<(PathBuf, PathBuf, OsString)>> {
    let mut args = env::args_os().skip(1);
    // Two exports can share a Cargo target directory and the same binary.
    // Read the active package path at launch, never from the build machine.
    let mut sdk = env::var_os("CARGO_MANIFEST_DIR")
        .filter(|_| env::var("CARGO_PKG_NAME").as_deref() == Ok(env!("CARGO_PKG_NAME")))
        .and_then(|path| Path::new(&path).parent().map(Path::to_owned));
    let mut lua = OsString::from("lua");
    let mut mode = None;
    let mut positional = false;
    while let Some(arg) = args.next() {
        let option = if positional {
            ""
        } else {
            arg.to_str().unwrap_or("")
        };
        match option {
            "--" => positional = true,
            "-h" | "--help" => return Ok(None),
            "--lua" => lua = args.next().ok_or("--lua needs a program")?,
            "--sdk" => sdk = Some(args.next().ok_or("--sdk needs a directory")?.into()),
            s if s.starts_with("--lua=") => lua = s[6..].into(),
            s if s.starts_with("--sdk=") => sdk = Some(s[6..].into()),
            s if s.starts_with('-') && s != "-" => return Err(format!("Unknown option {s}").into()),
            _ if mode.is_none() => mode = Some(PathBuf::from(arg)),
            _ => return Err("Expected one mode path".into()),
        }
    }
    Ok(Some((
        sdk.ok_or("Pass --sdk DIRECTORY when running a standalone binary")?,
        mode.ok_or("Missing mode path")?,
        lua,
    )))
}

fn main() -> ExitCode {
    let (sdk, mode, lua) = match options() {
        Ok(Some(paths)) => paths,
        Ok(None) => {
            println!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        Err(e) => {
            eprintln!("{e}\n{USAGE}");
            return ExitCode::from(2);
        }
    };
    match check(&sdk, &mode, &lua) {
        Ok(report) => {
            println!("{report:#}");
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("SDK check failed: {e}");
            ExitCode::FAILURE
        }
    }
}
