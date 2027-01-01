"""Patch only the disposable glide-pairing build tree."""

from pathlib import Path

src = Path("Rust/DeviceHubFFI/src")
protocol = src / "protocol.rs"
text = protocol.read_text()
anchor = """    let mut screen = open_screenshot_service(readiness, adapter, handshake).await?;
    let result = 'probe: loop {"""
insert = """    let mut screen = open_screenshot_service(readiness, adapter, handshake).await?;
    // An adapter clone shares the authenticated tunnel. Keep the launch future
    // pinned across screenshots and drop it with the input loop on disconnect.
    let launches = quick_launch::serve(adapter.clone(), handshake.clone());
    tokio::pin!(launches);
    let result = 'probe: loop {"""
select = "                _ = cancellation.changed() => break 'probe Ok(()),"
if text.count(anchor) != 1 or text.count(select) != 1:
    raise SystemExit("Unexpected screenshot loop")
text = text.replace(anchor, insert).replace(
    select,
    select
    + """
                _ = &mut launches => unreachable!("launch worker never completes"),""",
)
(src / "quick_launch.rs").write_bytes((Path(__file__).resolve().parents[1] / "Patches/quick-launch.rs").read_bytes())
protocol.write_text(text + '\ninclude!("quick_launch.rs");\n')

# Hover: the same launch, on an address that the app opens (devicectl's --payload-url).
service = Path("Vendor/idevice/idevice/src/services/core_device/app_service.rs")
text = service.read_text()
start = text.index("    pub async fn launch_application(")
end = text.index("    pub async fn list_processes(")
body = text[start:end]
head = body[: body.index("        let bundle_id = bundle_id.into();")]
opening = body.replace(
    head,
    """    pub async fn launch_application_opening(&mut self, bundle_id: &str, url: Option<&str>) -> Result<LaunchResponse, IdeviceError> {
        // Settings comes back on the page it was left on: it starts again. Other apps may hold unsaved work.
        let (arguments, kill_existing, start_suspended): (&[&str], bool, bool) = (&[], bundle_id == "com.apple.Preferences", false);
        let (environment, platform_options, stdio_uuid): (Option<plist::Dictionary>, Option<plist::Dictionary>, Option<uuid::Uuid>) = (None, None, None);
""",
).replace("let bundle_id = bundle_id.into();", "let bundle_id = bundle_id.to_string();")
anchor = """        let req: XPCObject = req.into();
"""
if opening.count(anchor) != 1:
    raise SystemExit("Unexpected launch request")
opening = opening.replace(
    anchor,
    """        let mut req = req;
        if let (Some(url), Some(options)) = (url, req.as_dictionary_mut().and_then(|r| r.get_mut("options")).and_then(|o| o.as_dictionary_mut())) {
            options.insert("payloadURL".into(), crate::plist!({ "relative": url }));
        }
"""
    + anchor,
)
service.write_text(text[:end] + opening + text[end:])
