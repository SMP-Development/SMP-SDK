//! The host speaks a line protocol. Values stay hex-encoded in the in-memory
//! store so an empty value, a missing field and a literal "-" remain distinct.
use super::Result;
use std::collections::BTreeMap;
use std::io::{BufRead, BufReader, Read, Write};

const PLAYER: &str = "00000000000000000000000000000001";

fn hex(text: &str) -> String {
    use std::fmt::Write;
    let mut result = String::with_capacity(text.len() * 2);
    for byte in text.as_bytes() {
        write!(result, "{byte:02x}").unwrap();
    }
    result
}

#[derive(Default)]
struct Store {
    players: BTreeMap<String, BTreeMap<String, String>>,
    shared: BTreeMap<String, String>,
    logs: BTreeMap<String, Vec<String>>,
    funds: BTreeMap<String, String>,
}

impl Store {
    fn request(&mut self, data: &str) -> Result<String> {
        let fields = data.split(' ').collect::<Vec<_>>();
        let &[op, owner, key, encoded] = fields.as_slice() else {
            return Err("Malformed data request".into());
        };
        let response = if owner == "-" {
            self.server(op, key, encoded)?
        } else {
            match op {
                "set" | "charset" => {
                    self.players
                        .entry(owner.into())
                        .or_default()
                        .insert(key.into(), encoded.into());
                    Some(encoded.to_owned())
                }
                "get" | "charget" => self
                    .players
                    .get(owner)
                    .and_then(|row| row.get(key))
                    .cloned(),
                "recordget" => Some(String::new()),
                "balance" | "stashbalance" => self.funds.get(op).cloned(),
                _ => return Err(format!("Test {op} using an SMP server with storage").into()),
            }
        };
        Ok(response.map_or_else(|| "missing".into(), |body| format!("value {body}")))
    }

    fn server(&mut self, op: &str, key: &str, encoded: &str) -> Result<Option<String>> {
        let value = match op {
            "get" => return Ok(self.shared.get(key).cloned()),
            "set" | "cas" => {
                let (old, new) = encoded.split_once(':').ok_or("Malformed storage update")?;
                let matched =
                    op == "set" || self.shared.get(key).map_or("-", String::as_str) == old;
                if matched {
                    if new == "-" {
                        self.shared.remove(key);
                    } else {
                        self.shared.insert(key.into(), new.into());
                    }
                }
                hex(if matched { "1" } else { "0" })
            }
            "characters" => {
                let query = encoded.split(':').collect::<Vec<_>>();
                let &[target, cursor, extra] = query.as_slice() else {
                    return Err("Malformed character search".into());
                };
                let rows = self
                    .players
                    .iter()
                    .filter(|(id, row)| {
                        id.as_str() > cursor && row.get(key).is_some_and(|v| v == target)
                    })
                    .take(64)
                    .map(|(id, row)| {
                        let mut record = hex(&format!("{id}\tSDK Probe\t"));
                        if let Some(value) = row.get(extra) {
                            record.push_str(value);
                        }
                        record
                    })
                    .collect::<Vec<_>>();
                rows.join("0a")
            }
            "keys" => {
                let prefix = if key == "-" { "" } else { key };
                let keys = self
                    .shared
                    .keys()
                    .filter(|k| k.starts_with(prefix))
                    .map(String::as_str)
                    .collect::<Vec<_>>();
                hex(&keys.join("\n"))
            }
            "log" => {
                self.logs
                    .entry(key.into())
                    .or_default()
                    .push(encoded.into());
                String::new()
            }
            "readlog" => {
                let limit: usize = encoded.parse()?;
                let rows = self.logs.get(key).map_or(&[][..], Vec::as_slice);
                rows[rows.len().saturating_sub(limit)..].join("0a")
            }
            _ => return Err(format!("Unknown server store operation {op}").into()),
        };
        Ok(Some(value))
    }
}

struct Probe<W, R> {
    input: W,
    output: R,
    store: Store,
}

impl<W: Write, R: BufRead> Probe<W, R> {
    fn event(&mut self, name: &str, id: &str, value: &str) -> Result<String> {
        writeln!(self.input, "{name} {id} {} 1001", hex(value))?;
        self.input.flush()?;
        for line in self.output.by_ref().lines() {
            let line = line?;
            let (kind, body) = line.split_once(' ').unwrap_or((&line, ""));
            match kind {
                "ok" => return Ok(body.into()),
                "chat" | "dimension" | "watch" | "voicepeer" | "seatstate" | "publicmodel" => {
                    continue
                }
                "kick" => return Err(format!("Probe player was kicked during {name}").into()),
                "data" => {
                    writeln!(self.input, "{}", self.store.request(body)?)?;
                    self.input.flush()?;
                }
                _ => break,
            }
        }
        Err(format!("Lua {name} failed or timed out").into())
    }
}

pub fn run(input: impl Write, output: impl Read) -> Result<(String, [f64; 5])> {
    let mut probe = Probe {
        input,
        output: BufReader::new(output),
        store: Store::default(),
    };
    let features = probe.event("ready", "-", "")?;
    let initial: BTreeMap<String, String> =
        serde_json::from_str(&probe.event("initialdata", "-", "")?)?;
    let player = probe.store.players.entry(PLAYER.into()).or_default();
    for (key, value) in initial {
        player.insert(key, hex(&value));
    }
    let funds = probe.event("openingfunds", "-", "")?;
    let mut amounts = funds.split_whitespace();
    for name in ["balance", "stashbalance"] {
        probe
            .store
            .funds
            .insert(name.into(), hex(amounts.next().unwrap_or("0")));
    }
    probe.event("serverstart", "-", "")?;
    probe.event("join", PLAYER, "0 0\nSDK Probe")?;
    let spawn = probe.event("spawn", PLAYER, "")?;
    let mut numbers = spawn.split_whitespace();
    let mut pose = [0.0; 5];
    const INVALID: &str = "Spawn must contain five finite numbers";
    for coordinate in &mut pose {
        *coordinate = numbers
            .next()
            .and_then(|s| s.parse::<f64>().ok())
            .filter(|x| x.is_finite())
            .ok_or(INVALID)?;
    }
    if numbers.next().is_some() {
        return Err(INVALID.into());
    }
    Ok((features, pose))
}
