//! Transcript layout needs only the logical screen size. ZGX's normal image
//! loader decodes GIF frames synchronously, even for an image_size query.
use std::{
    cell::RefCell, collections::HashMap, fs::File, io::Read, path::Path, rc::Rc, sync::Arc,
    time::SystemTime,
};
use tokio::sync::{Semaphore, oneshot};
use zgx_script::{ScriptHost, Value};

const MAX_BYTES: u64 = 64 << 20;
static DECODERS: Semaphore = Semaphore::const_new(2);

fn dimensions(header: &[u8; 10]) -> Option<(u16, u16)> {
    if !matches!(&header[..6], b"GIF87a" | b"GIF89a") {
        return None;
    }
    let w = u16::from_le_bytes([header[6], header[7]]);
    let h = u16::from_le_bytes([header[8], header[9]]);
    (w > 0 && h > 0).then_some((w, h))
}

#[derive(Default)]
struct Headers(HashMap<String, (SystemTime, u64, (u16, u16))>);

impl Headers {
    fn size(&mut self, path: &str) -> Option<(u16, u16)> {
        let info = std::fs::metadata(path).ok()?;
        if !info.is_file() || info.len() > MAX_BYTES {
            return None;
        }
        let modified = info.modified().ok()?;
        if let Some(&(stamp, len, size)) = self.0.get(path)
            && stamp == modified
            && len == info.len()
        {
            return Some(size);
        }
        let mut header = [0; 10];
        File::open(path).ok()?.read_exact(&mut header).ok()?;
        let size = dimensions(&header)?;
        if self.0.len() >= 512 {
            self.0.clear();
        }
        self.0.insert(path.to_owned(), (modified, info.len(), size));
        Some(size)
    }
}

fn decode(path: &str) -> Result<Arc<zgx::image::ImageData>, String> {
    let file = File::open(path).map_err(|e| e.to_string())?;
    if !file
        .metadata()
        .is_ok_and(|m| m.is_file() && m.len() <= MAX_BYTES)
    {
        return Err("Not a regular image under 64 MiB".into());
    }
    let mut bytes = Vec::new();
    file.take(MAX_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    if bytes.len() as u64 > MAX_BYTES {
        return Err("Image exceeds 64 MiB".into());
    }
    zgx_gpu::assets::decode_image_kept(bytes.into()).map_err(|e| e.to_string())
}

// Reuse host image names. A slow completion may only publish into the slot
// it reserved, even when the user has switched chats and reused that slot.
#[derive(Default)]
struct Slots(Vec<Option<Rc<()>>>);

impl Slots {
    fn reserve(&mut self) -> usize {
        let i = self
            .0
            .iter()
            .position(Option::is_none)
            .unwrap_or(self.0.len());
        if i == self.0.len() {
            self.0.push(None);
        }
        self.0[i] = Some(Rc::new(()));
        i
    }
}

pub fn install(host: &ScriptHost) {
    host.shared("reply_gif.enabled", true);
    let headers = RefCell::new(Headers::default());
    host.function("reply_gif.size", move |arg| {
        let path = crate::auth::text(&arg);
        if !Path::new(&path).is_absolute() {
            return Value::Nil;
        }
        match headers.borrow_mut().size(&path) {
            Some((w, h)) => {
                Value::record([("w", Value::Num(w.into())), ("h", Value::Num(h.into()))])
            }
            None => Value::Nil,
        }
    });
    let slots = Rc::new(RefCell::new(Slots::default()));
    let pool = slots.clone();
    host.function("reply_gif.reserve", move |_| {
        Value::Num(pool.borrow_mut().reserve() as f64)
    });
    let (pool, images) = (slots.clone(), host.clone());
    host.function("reply_gif.release", move |arg| {
        if let Some(i) = arg.as_f64().map(|n| n as usize)
            && let Some(slot) = pool.borrow_mut().0.get_mut(i)
        {
            slot.take();
            images.image(&format!("reply-gif-{i}"), None);
        }
        Value::Nil
    });
    let images = host.clone();
    host.async_action("reply_gif.load", move |arg| {
        let path = arg.field("path").map(crate::auth::text).unwrap_or_default();
        let slot = arg
            .field("slot")
            .and_then(Value::as_f64)
            .map(|i| i as usize);
        let request = slot.and_then(|i| {
            let pool = slots.borrow();
            Some((i, Rc::downgrade(pool.0.get(i)?.as_ref()?)))
        });
        let images = images.clone();
        async move {
            let (i, ticket) = request.ok_or("Missing GIF slot")?;
            if !Path::new(&path).is_absolute() {
                return Err("Missing image path".into());
            }
            let permit = DECODERS.acquire().await.map_err(|e| e.to_string())?;
            if ticket.upgrade().is_none() {
                return Ok(Value::Nil);
            }
            let (send, receive) = oneshot::channel();
            std::thread::Builder::new()
                .name("reply-gif".into())
                .spawn(move || {
                    let _permit = permit;
                    let _ = send.send(decode(&path));
                })
                .map_err(|e| e.to_string())?;
            let result = receive.await;
            if ticket.upgrade().is_none() {
                return Ok(Value::Nil);
            }
            let image = result.map_err(|e| e.to_string())??;
            let key = format!("reply-gif-{i}");
            images.image(&key, Some(image));
            Ok(Value::from(format!("host:{key}").as_str()))
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn header_only_and_replacement() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let p = file.path().to_str().unwrap();
        let mut cache = Headers::default();
        std::fs::write(p, b"GIF89a\x80\x02\xe0\x01").unwrap();
        assert_eq!(cache.size(p), Some((640, 480)));
        std::fs::write(p, b"GIF87a\x02\0\x03\0more").unwrap();
        assert_eq!(cache.size(p), Some((2, 3)));
        assert_eq!(dimensions(b"GIF89a\0\0\x01\0"), None);
        assert_eq!(dimensions(b"broken1234"), None);
    }

    #[test]
    fn released_slot_cannot_receive_an_old_decode() {
        let mut slots = Slots::default();
        let i = slots.reserve();
        let old = Rc::downgrade(slots.0[i].as_ref().unwrap());
        slots.0[i].take();
        assert_eq!(slots.reserve(), i);
        assert!(old.upgrade().is_none());
    }
}
