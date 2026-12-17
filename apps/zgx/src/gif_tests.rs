use zgx::scene::{NodeId, NodeKind};
use zgx_script::{ScriptHost, testing::TestApp};

fn mount() -> TestApp {
    let path = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("ui/reply_pictures_fixture.luau");
    let app = TestApp::new(|runtime| ScriptHost::new(runtime, path));
    app.ui.scene.borrow_mut().resize(1000., 7000.);
    app.frames(30);
    assert_eq!(app.error(), None, "the fixture failed");
    app
}

fn animated_under(app: &TestApp, root: NodeId) -> usize {
    let scene = app.ui.scene.borrow();
    let mut stack = vec![root];
    let mut n = 0;
    while let Some(id) = stack.pop() {
        if let NodeKind::Image(data) = scene.kind(id)
            && data.animation().is_some_and(|a| a.len() > 1)
        {
            n += 1;
        }
        stack.extend_from_slice(scene.children(id));
    }
    n
}

#[test]
fn a_gif_in_a_reply_and_its_lightbox_plays() {
    let mut app = mount();
    let tile = "role:button \"Open The spinner\"";
    let shown = app.wait_until(|app| app.find(tile).is_some());
    if !shown {
        let tree = app.tree();
        let near: Vec<&str> = tree.lines().filter(|l| l.contains("pinner") || l.contains("GIF") || l.contains("Open ")).collect();
        panic!("the GIF's tile never showed:\n{}", near.join("\n"));
    }
    app.frames(20);
    let tile_id = app.target(tile).expect("the GIF's tile");
    assert_eq!(animated_under(&app, tile_id), 1, "the reply's GIF carries its animation");

    let root = app.ui.scene.borrow().root();
    let before = animated_under(&app, root);
    app.click(tile);
    app.frames(60);
    let after = animated_under(&app, root);
    assert!(after > before, "the lightbox's picture carries the animation ({before} → {after})");
    assert_eq!(app.error(), None);
}

#[test]
fn absolute_gif_in_a_reply_loads_and_releases_its_animation() {
    use zgx_script::Value;
    let ui = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("ui");
    let file = ui.join("assets/pictures/blink.gif");
    let mut app = TestApp::new(|runtime| {
        let host = ScriptHost::new(runtime, ui.join("reply_pictures_fixture.luau"));
        crate::reply_gif::install(&host);
        host
    });
    app.ui.scene.borrow_mut().resize(1000., 800.);
    app.frames(5);
    let root = app.ui.scene.borrow().root();
    let messages = serde_json::json!([{
        "id": "reply", "role": "assistant", "text": "", "blocks": [{
            "id": "tray", "kind": "images", "images": [
                {"id": "one", "path": file, "name": "local.gif"}
            ]
        }]
    }]);
    let set = |app: &TestApp, json: &str| {
        app.host.set_state("fixture_messages_v3", Value::from_json(json).unwrap()).unwrap();
    };
    set(&app, "[]");
    app.frames(30);
    assert_eq!(animated_under(&app, root), 0);
    set(&app, &messages.to_string());
    assert!(app.wait_until(|app| animated_under(app, root) == 1), "{:?}", app.error());
    set(&app, "[]");
    app.frames(30);
    assert_eq!(animated_under(&app, root), 0);
    assert_eq!(app.error(), None);
}
