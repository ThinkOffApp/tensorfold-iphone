#!/usr/bin/env python3
"""The shortcut behind "turn on the flashlight" in Voice Remote: make.py BUNDLE_ID TEAM_ID APP_NAME OUT.shortcut

It asks the app what was said (RemoteSwitchIntent) and switches that: flashlight, Wi-Fi or brightness in steps of ten.
Signed by Apple for anyone (shortcuts sign), because iOS takes no unsigned one. The file has nothing personal in it."""
import plistlib, subprocess, sys, tempfile, os, uuid

def uid(name): return str(uuid.uuid5(uuid.NAMESPACE_URL, "localfrontier-remote-" + name)).upper()

def build(bundle, team, app):
    said = uid("said")
    acts = [{"WFWorkflowActionIdentifier": bundle + ".RemoteSwitchIntent",
             "WFWorkflowActionParameters": {"UUID": said, "AppIntentDescriptor": {
                 "TeamIdentifier": team, "BundleIdentifier": bundle, "Name": app, "AppIntentIdentifier": "RemoteSwitchIntent"}}}]
    def when(word, ident, params):
        g = uid("if " + word)
        acts.append({"WFWorkflowActionIdentifier": "is.workflow.actions.conditional", "WFWorkflowActionParameters": {
            "GroupingIdentifier": g, "WFControlFlowMode": 0, "WFCondition": 4, "WFConditionalActionString": word,
            "WFInput": {"Type": "Variable", "Variable": {"Value": {"OutputUUID": said, "OutputName": "What was said", "Type": "ActionOutput"},
                                                         "WFSerializationType": "WFTextTokenAttachment"}}}})
        acts.append({"WFWorkflowActionIdentifier": ident, "WFWorkflowActionParameters": params})
        acts.append({"WFWorkflowActionIdentifier": "is.workflow.actions.conditional", "WFWorkflowActionParameters": {
            "GroupingIdentifier": g, "WFControlFlowMode": 2}})
    for on in (True, False):
        when("flashlight " + ("on" if on else "off"), "is.workflow.actions.flashlight",
             {"operation": "set", "WFFlashlightSetting": "On" if on else "Off"})
        when("wifi " + ("on" if on else "off"), "is.workflow.actions.wifi.set", {"operation": "set", "OnValue": on})
    for p in range(0, 101, 10):
        when("brightness %d" % p, "is.workflow.actions.setbrightness", {"WFBrightness": p / 100})
    return {"WFWorkflowActions": acts, "WFWorkflowClientVersion": "2700.0.4", "WFWorkflowMinimumClientVersion": 900,
            "WFWorkflowMinimumClientVersionString": "900", "WFWorkflowHasShortcutInputVariables": False, "WFWorkflowImportQuestions": [],
            "WFWorkflowInputContentItemClasses": [], "WFWorkflowOutputContentItemClasses": [], "WFWorkflowTypes": [],
            "WFWorkflowIcon": {"WFWorkflowIconStartColor": 3679049983, "WFWorkflowIconGlyphNumber": 59511}}

if __name__ == "__main__":
    bundle, team, app, out = sys.argv[1:5]
    with tempfile.TemporaryDirectory() as d:
        # A name of its own: two files called raw.shortcut, signed at the same moment, came out mixed up (28 Dec 2026).
        raw = os.path.join(d, bundle + ".shortcut")
        with open(raw, "wb") as f: plistlib.dump(build(bundle, team, app), f, fmt=plistlib.FMT_BINARY)
        sys.exit(subprocess.run(["shortcuts", "sign", "--mode", "anyone", "--input", raw, "--output", out]).returncode)
