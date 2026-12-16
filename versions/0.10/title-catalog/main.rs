//! Local Xbox 1.0.2.1 SDK metadata reader. No game files are bundled.
use roxmltree::{Document, Node};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::{env, fs, process::Command};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
type Names = BTreeMap<u32, String>;
type Rows = Vec<Vec<String>>;
const SPRITES: &str = "data.rpf/data/ui/loose/map/data/blip_data.#mt";
const SCENARIOS: &str = "data.rpf/data/scenario/info";
const CONDITIONAL: &str = "data.rpf/data/scenario/conditionalanims";
const ANIM: &str = "anim.rpf/anim/ingame";
const ITEMS: &str = "packs.rpf/packs/base/data/weapons/weapon_metadata.rpf/entries";
const HELP: &str = concat!(
    "smp-title-catalog check-build --game DIR\n",
    "smp-title-catalog icons|scenarios|weapons|clips --game DIR --reader OPENRAGE ",
    "[--names FILE] [--archive PACK] [--dictionary NAME]"
);

fn check_build(game: &Path) -> Result<()> {
    check_header(fs::File::open(game.join("game_scarlett_master.exe"))?)
}
fn check_header(mut f: impl Read + Seek) -> Result<()> {
    let mut dos = [0u8; 64];
    f.read_exact(&mut dos)?;
    if &dos[..2] != b"MZ" {
        return Err("invalid executable".into());
    }
    f.seek(SeekFrom::Start(
        u32::from_le_bytes(dos[60..].try_into()?) as u64
    ))?;
    let mut pe = [0u8; 12];
    f.read_exact(&mut pe)?;
    if &pe[..6] != b"PE\0\0\x64\x86" || u32::from_le_bytes(pe[8..].try_into()?) != 1794606036 {
        return Err("expected Xbox 1.0.2.1".into());
    }
    Ok(())
}
fn joaat(name: &str) -> u32 {
    let mut n = 0u32;
    for b in name.bytes() {
        n = n
            .wrapping_add(b.to_ascii_lowercase() as u32)
            .wrapping_mul(1025);
        n ^= n >> 6;
    }
    n = n.wrapping_mul(9);
    (n ^ (n >> 11)).wrapping_mul(32769)
}
fn index(names: &mut Names, text: &str) -> Result<()> {
    for s in text.lines().map(str::trim) {
        if !(1..=160).contains(&s.len())
            || !s
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"_@.-".contains(&c))
        {
            continue;
        }
        let key = joaat(s);
        if names
            .insert(key, s.to_ascii_lowercase())
            .is_some_and(|old| !old.eq_ignore_ascii_case(s))
        {
            return Err(format!("ambiguous asset name at {}", hex(key)).into());
        }
    }
    Ok(())
}
fn hex(n: u32) -> String {
    format!("0x{n:08x}")
}
fn resolved(names: &Names, n: u32) -> String {
    names.get(&n).cloned().unwrap_or_default()
}
fn number(x: Node) -> Result<u32> {
    let s = x.attribute("value").ok_or("missing value")?;
    Ok(u32::from_str_radix(
        s.strip_prefix("0x")
            .or_else(|| s.strip_prefix("0X"))
            .unwrap_or(s),
        16,
    )?)
}
fn children<'a, 'b>(root: Node<'a, 'b>, path: &str) -> Vec<Node<'a, 'b>> {
    path.split('/').fold(vec![root], |nodes, tag| {
        nodes
            .into_iter()
            .flat_map(|x| x.children())
            .filter(|x| x.has_tag_name(tag))
            .collect()
    })
}
fn field(root: Node, path: &str) -> Result<u32> {
    number(
        *children(root, path)
            .first()
            .ok_or_else(|| format!("missing field {path}"))?,
    )
}
fn table(names: &[&str]) -> Rows {
    vec![names.iter().map(|s| s.to_string()).collect()]
}
fn csv(rows: Rows, mut output: impl Write) -> Result<()> {
    for row in rows {
        for (i, s) in row.into_iter().enumerate() {
            if i != 0 {
                output.write_all(b",")?;
            }
            if s.contains([',', '"', '\r', '\n']) {
                write!(output, "\"{}\"", s.replace('"', "\"\""))?
            } else {
                output.write_all(s.as_bytes())?;
            }
        }
        output.write_all(b"\n")?;
    }
    output.flush()?;
    Ok(())
}

trait Reader {
    fn read(&self, args: &[&str]) -> Result<String>;
    fn files(&self, dir: &str, recursive: bool) -> Result<Vec<Value>> {
        let text = if recursive {
            self.read(&["ls", "--json", "-r", dir])?
        } else {
            self.read(&["ls", "--json", dir])?
        };
        Ok(serde_json::from_str(&text)?)
    }
    fn documents(&self, dir: &str, mut visit: impl FnMut(&str, Node) -> Result<()>) -> Result<()> {
        for entry in self.files(dir, false)? {
            let path = entry["path"].as_str().ok_or("missing entry path")?;
            if let Some(name) = path.strip_suffix(".#mt") {
                let xml = self.read(&["xml", &format!("{dir}/{path}")])?;
                visit(name, Document::parse(&xml)?.root_element())?;
            }
        }
        Ok(())
    }
}
struct OpenRage {
    exe: PathBuf,
    game: PathBuf,
}
impl Reader for OpenRage {
    fn read(&self, args: &[&str]) -> Result<String> {
        let out = Command::new(&self.exe)
            .arg("--game")
            .arg(&self.game)
            .args(args)
            .output()?;
        if !out.status.success() {
            return Err(format!("reader failed on {}", args[0]).into());
        }
        Ok(String::from_utf8(out.stdout)?)
    }
}
fn icons(reader: &impl Reader, names: &Names) -> Result<Rows> {
    let xml = reader.read(&["xml", SPRITES])?;
    let doc = Document::parse(&xml)?;
    let mut rows = table(&["table", "hash", "name"]);
    for (name, path) in [
        ("sprite", "hash_02D93D40/hash_728CEC21/Item"),
        ("style_or_modifier", "hash_F78B2BC9/Item"),
    ] {
        let entries = children(doc.root_element(), path);
        if entries.is_empty() {
            return Err(format!("missing map {name} table").into());
        }
        for item in entries {
            let key = field(item, "key")?;
            rows.push(vec![name.into(), hex(key), resolved(names, key)]);
        }
    }
    Ok(rows)
}
fn scenarios(reader: &impl Reader, names: &Names) -> Result<Rows> {
    let mut props: BTreeMap<u32, BTreeSet<String>> = BTreeMap::new();
    reader.documents(CONDITIONAL, |_, root| {
        for variant in children(root, "hash_61E6069A/Item") {
            let entry = props.entry(field(variant, "hash_ACEC22BE")?).or_default();
            for node in variant
                .descendants()
                .filter(|n| n.has_tag_name("hash_B655E4E7") && n.has_attribute("value"))
            {
                let id = number(node)?;
                if id != 0 {
                    entry.insert(names.get(&id).cloned().unwrap_or_else(|| hex(id)));
                }
            }
        }
        Ok(())
    })?;
    let mut rows = table(&["group", "hash", "name", "prop_types"]);
    reader.documents(SCENARIOS, |group, root| {
        let items = *children(root, "hash_E1024072")
            .first()
            .ok_or("unknown scenario schema")?;
        for item in children(items, "Item") {
            let key = field(item, "hash_ACEC22BE")?;
            let mut observed = BTreeSet::new();
            for variant in children(item, "hash_61E6069A/hash_61E6069A/Item") {
                if let Some(set) = props.get(&number(variant)?) {
                    observed.extend(set.iter().map(String::as_str));
                }
            }
            rows.push(vec![
                group.into(),
                hex(key),
                resolved(names, key),
                observed.into_iter().collect::<Vec<_>>().join("|"),
            ]);
        }
        Ok(())
    })?;
    Ok(rows)
}
fn inventory(reader: &impl Reader, names: &Names) -> Result<Rows> {
    let mut types = BTreeMap::new();
    let mut variants = BTreeMap::new();
    reader.documents(ITEMS, |_, root| {
        for item in children(root, "hash_B411FA7E/Item") {
            match item.attribute("type") {
                Some("hash_454C2E3B") => {
                    let mut clips = vec![];
                    for n in children(item, "hash_6D43951C/Item/hash_D1E4788A") {
                        clips.push(
                            n.attribute("value")
                                .ok_or("missing count")?
                                .parse::<i64>()?
                                .to_string(),
                        );
                    }
                    types.insert(
                        field(item, "hash_ACEC22BE")?,
                        (
                            field(item, "hash_66239F17")?,
                            field(item, "hash_5CCEFFC2")?,
                            clips.join("|"),
                        ),
                    );
                }
                Some("hash_BC92474A") => {
                    variants.insert(field(item, "hash_ACEC22BE")?, field(item, "hash_A99C100B")?);
                }
                _ => {}
            }
        }
        Ok(())
    })?;
    if types.is_empty() || variants.is_empty() {
        return Err("missing inventory tables".into());
    }
    let mut rows = table(&[
        "weapon_type",
        "name",
        "group",
        "slot",
        "clip_sizes",
        "item_hashes",
    ]);
    let mut entries: Vec<_> = types.into_iter().collect();
    entries.sort_by_cached_key(|(k, _)| names.get(k).cloned().unwrap_or_else(|| hex(*k)));
    for (key, (group, slot, clips)) in entries {
        let related = variants
            .iter()
            .filter_map(|(&k, &v)| (v == key).then(|| hex(k)))
            .collect::<Vec<_>>()
            .join("|");
        rows.push(vec![
            hex(key),
            resolved(names, key),
            hex(group),
            hex(slot),
            clips,
            related,
        ]);
    }
    Ok(rows)
}
fn clips(reader: &impl Reader, archive: Option<&str>, dictionary: Option<&str>) -> Result<Rows> {
    let mut rows = table(&["archive", "dictionary", "clip", "seconds"]);
    let (mut matched, mut found) = (false, false);
    for entry in reader.files(ANIM, true)? {
        if entry["kind"] != "rpf" {
            continue;
        }
        let pack = entry["path"].as_str().ok_or("missing archive path")?;
        if archive.is_some_and(|s| s != pack) {
            continue;
        }
        matched = true;
        let base = format!("{ANIM}/{pack}");
        for file in reader.files(&base, false)? {
            let path = file["path"].as_str().ok_or("missing dictionary path")?;
            let Some(name) = path.strip_suffix(".#cd") else {
                continue;
            };
            match dictionary {
                None => {
                    rows.push(vec![pack.into(), name.into(), String::new(), String::new()]);
                    continue;
                }
                Some(selected) if selected != name => continue,
                _ => found = true,
            }
            for line in reader.read(&["clips", &format!("{base}/{path}")])?.lines() {
                if !line.starts_with(char::is_whitespace) {
                    continue;
                }
                let mut it = line.split_whitespace();
                let (Some(clip), Some(duration)) = (it.next(), it.next()) else {
                    continue;
                };
                let Some(seconds) = duration.strip_suffix('s') else {
                    continue;
                };
                if seconds.is_empty()
                    || !seconds.bytes().all(|b| b.is_ascii_digit() || b == b'.')
                    || seconds.parse::<f64>().is_err()
                {
                    continue;
                }
                rows.push(vec![pack.into(), name.into(), clip.into(), seconds.into()]);
            }
        }
    }
    if archive.is_some() && !matched {
        return Err("archive missing from title".into());
    }
    if dictionary.is_some() && !found {
        return Err("animation dictionary missing".into());
    }
    Ok(rows)
}
fn game_directory(path: &Path) -> io::Result<PathBuf> {
    // On Windows canonicalize adds the verbatim prefix. OpenRAGE 0.6
    // then fails to resolve archive members even when check_build passes.
    // Keep the same absolute path for both the title check and the reader.
    std::path::absolute(path)
}

fn main() -> Result<()> {
    let mut args = env::args_os().skip(1);
    let kind = args.next().ok_or(HELP)?;
    if kind == "--help" {
        println!("{HELP}");
        return Ok(());
    }
    let mut opts = BTreeMap::new();
    while let Some(k) = args.next() {
        let key = k.to_str().ok_or(HELP)?;
        if !matches!(
            key,
            "--reader" | "--game" | "--archive" | "--dictionary" | "--names"
        ) {
            return Err(HELP.into());
        }
        let value = args.next().ok_or(HELP)?;
        if value.is_empty() || opts.insert(key.to_owned(), value).is_some() {
            return Err(HELP.into());
        }
    }
    if kind == "check-build" {
        if opts.len() != 1 {
            return Err(HELP.into());
        }
        return check_build(Path::new(opts.get("--game").ok_or(HELP)?));
    }
    let text = |key: &str| opts.get(key).map(|p| p.to_str().ok_or(HELP)).transpose();
    let (archive, dictionary) = (text("--archive")?, text("--dictionary")?);
    if kind != "clips" && (archive.is_some() || dictionary.is_some()) {
        return Err(HELP.into());
    }
    let reader = OpenRage {
        exe: fs::canonicalize(opts.get("--reader").ok_or(HELP)?)?,
        game: game_directory(Path::new(opts.get("--game").ok_or(HELP)?))?,
    };
    check_build(&reader.game)?;
    let mut names = Names::new();
    index(&mut names, include_str!("../catalogs/known-names.txt"))?;
    if let Some(extra) = opts.get("--names") {
        index(&mut names, &fs::read_to_string(extra)?)?;
    }
    let rows = match kind.to_str().ok_or(HELP)? {
        "icons" => icons(&reader, &names)?,
        "scenarios" => scenarios(&reader, &names)?,
        "weapons" => inventory(&reader, &names)?,
        "clips" => clips(&reader, archive, dictionary)?,
        _ => return Err(HELP.into()),
    };
    csv(rows, io::BufWriter::new(io::stdout().lock()))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reader_gets_an_ordinary_absolute_directory() {
        let path = game_directory(Path::new("title with spaces")).unwrap();
        assert!(path.is_absolute());
        assert!(path.ends_with("title with spaces"));
        #[cfg(windows)]
        assert!(!path.as_os_str().to_string_lossy().starts_with(r"\\?\"));
    }

    #[test]
    fn accept_only_a_complete_matching_header() {
        let mut pe = [0u8; 92];
        pe[..2].copy_from_slice(b"MZ");
        pe[60..64].copy_from_slice(&80u32.to_le_bytes());
        pe[80..86].copy_from_slice(b"PE\0\0\x64\x86");
        pe[88..].copy_from_slice(&1794606036u32.to_le_bytes());
        check_header(io::Cursor::new(pe)).unwrap();
        for index in [0, 60, 80, 84, 88] {
            let mut other = pe;
            other[index] ^= 1;
            assert!(check_header(io::Cursor::new(other)).is_err());
        }
        for length in [0, 63, 64, 91] {
            assert!(check_header(io::Cursor::new(&pe[..length])).is_err());
        }
    }

    struct Sample;
    impl Reader for Sample {
        fn read(&self, cmd: &[&str]) -> Result<String> {
            Ok(match cmd {
        ["ls","--json","-r",ANIM]=>r#"[{"path":"p.rpf","kind":"rpf"}]"#,
        ["ls","--json",path] if path.ends_with("p.rpf")=>r#"[{"path":"walk.#cd"}]"#,
        ["ls","--json",_]=>r#"[{"path":"stand.#mt"}]"#,
        ["clips",_]=>"header\n idle 1.20s loop\n done 0.6s end",
        ["xml",SPRITES]=>r#"<x><hash_02D93D40><hash_728CEC21><Item><key value="0x1"/></Item></hash_728CEC21></hash_02D93D40><hash_F78B2BC9><Item><key value="0x2"/></Item></hash_F78B2BC9></x>"#,
        ["xml",path] if path.starts_with(CONDITIONAL)=>r#"<x><hash_61E6069A><Item><hash_ACEC22BE value="0x7A"/><nested><hash_B655E4E7 value="0x83"/></nested></Item><Item><hash_ACEC22BE value="99"/><hash_B655E4E7 value="84"/></Item></hash_61E6069A></x>"#,
        ["xml",path] if path.starts_with(SCENARIOS)=>r#"<root><hash_E1024072><Item><hash_ACEC22BE value="1"/><hash_61E6069A><hash_61E6069A><Item value="0x0000007A"/></hash_61E6069A></hash_61E6069A></Item><Item><hash_ACEC22BE value="2"/></Item></hash_E1024072></root>"#,
        ["xml",path] if path.starts_with(ITEMS)=>r#"<x><hash_B411FA7E><Item type="hash_454C2E3B"><hash_ACEC22BE value="a"/><hash_66239F17 value="b"/><hash_5CCEFFC2 value="c"/><hash_6D43951C><Item><hash_D1E4788A value="2"/></Item></hash_6D43951C></Item><Item type="hash_BC92474A"><hash_ACEC22BE value="f"/><hash_A99C100B value="a"/></Item></hash_B411FA7E></x>"#,
        _=>return Err("unexpected query".into())
     }.into())
        }
    }
    #[test]
    fn scenario_props_only_from_referenced_variants() {
        let rows = scenarios(&Sample, &Names::from([(0x83, "hammer".into())])).unwrap();
        assert_eq!(rows[1][3], "hammer");
        assert_eq!(rows[2][3], "");
    }
    #[test]
    fn namespaces_and_csv() {
        let mut names = Names::new();
        index(&mut names, include_str!("../catalogs/known-names.txt")).unwrap();
        assert!(!names.is_empty());
        assert_eq!(joaat("TeSt"), joaat("test"));
        assert_eq!(icons(&Sample, &names).unwrap()[2][0], "style_or_modifier");
        assert_eq!(inventory(&Sample, &names).unwrap()[1][5], "0x0000000f");
        let mut b = vec![];
        csv(vec![vec!["a,b".into(), "c\"d".into()]], &mut b).unwrap();
        assert_eq!(b, b"\"a,b\",\"c\"\"d\"\n");
    }
    #[test]
    fn archive_filter_and_exact_dictionary() {
        assert_eq!(clips(&Sample, None, None).unwrap()[1][1], "walk");
        let found = clips(&Sample, Some("p.rpf"), Some("walk")).unwrap();
        assert_eq!(found[1], ["p.rpf", "walk", "idle", "1.20"]);
        assert!(clips(&Sample, None, Some("missing")).is_err());
        assert!(clips(&Sample, Some("other"), None).is_err());
    }
}
