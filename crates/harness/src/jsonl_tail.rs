use std::path::PathBuf;

use serde_json::Value;

pub(crate) struct TailReader {
    path: PathBuf,
    offset: u64,
    carry: Vec<u8>,
}

impl TailReader {
    pub(crate) fn new(path: PathBuf) -> Self {
        Self {
            path,
            offset: 0,
            carry: Vec::new(),
        }
    }

    pub(crate) fn read_new(&mut self) -> Vec<Value> {
        use std::io::{Read as _, Seek as _};
        let Ok(mut file) = std::fs::File::open(&self.path) else {
            return Vec::new();
        };
        if file.seek(std::io::SeekFrom::Start(self.offset)).is_err() {
            return Vec::new();
        }
        let mut bytes = Vec::new();
        let Ok(read) = file.read_to_end(&mut bytes) else {
            return Vec::new();
        };
        self.offset += read as u64;
        self.carry.extend_from_slice(&bytes);
        let whole = self.carry.iter().rposition(|b| *b == b'\n').map_or(0, |nl| nl + 1);
        let entries = self.carry[..whole]
            .split(|b| *b == b'\n')
            .filter_map(|line| serde_json::from_slice(line).ok())
            .collect();
        self.carry.drain(..whole);
        entries
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::io::Write as _;

    #[test]
    fn a_tail_reads_each_record_once_when_its_line_is_whole() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("agent-t1.jsonl");
        let mut tail = TailReader::new(path.clone());
        assert!(tail.read_new().is_empty());
        let mut file = std::fs::File::create(&path).unwrap();
        write!(file, "{{\"n\":1}}\nnot json\n{{\"n\":").unwrap();
        assert_eq!(tail.read_new(), [json!({"n": 1})]);
        assert!(tail.read_new().is_empty());
        write!(file, "2}}\n{{\"n\":3}}\n").unwrap();
        assert_eq!(tail.read_new(), [json!({"n": 2}), json!({"n": 3})]);
        assert!(tail.read_new().is_empty());
    }
}
