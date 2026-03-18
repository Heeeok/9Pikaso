#!/usr/bin/env python3
"""
Pikaso Settings — Web UI for config.json
Usage: python3 pikaso_settings.py
Opens http://localhost:9090 in your browser.

AI Generate: set OPENAI_API_KEY env var, or use Boricha (ChatGPT web) mode.
"""

import json, os, sys, webbrowser, time, subprocess, threading, base64, re
from http.server import HTTPServer, BaseHTTPRequestHandler
from pathlib import Path
from urllib.request import Request, urlopen
from urllib.error import URLError

PORT = 9090
CONFIG_PATH  = Path(__file__).parent / "config.json"
APIKEYS_PATH = Path(__file__).parent / ".pikaso_apikeys.json"
PRESETS_PATH = Path(__file__).parent / ".pikaso_presets.json"
BORICHA_DIR  = Path(__file__).parent.parent / "4Boricha"
NUM_PRESETS  = 5


# ---------------------------------------------------------------------------
# API Key storage (separate file, not in config.json)
# ---------------------------------------------------------------------------

def load_apikeys() -> dict:
    if APIKEYS_PATH.exists():
        try:
            return json.loads(APIKEYS_PATH.read_text())
        except Exception:
            pass
    return {"openai_api_key": ""}


def save_apikeys(data: dict):
    tmp = APIKEYS_PATH.with_suffix('.tmp')
    tmp.write_text(json.dumps(data, indent=2))
    tmp.replace(APIKEYS_PATH)


# ---------------------------------------------------------------------------
# Preset storage (5 slots)
# ---------------------------------------------------------------------------

def load_presets() -> list:
    """Returns list of NUM_PRESETS slots; each slot is None or {name, config}."""
    empty = [None] * NUM_PRESETS
    if PRESETS_PATH.exists():
        try:
            data = json.loads(PRESETS_PATH.read_text())
            slots = data if isinstance(data, list) else empty
            # pad / trim to NUM_PRESETS
            slots = (slots + empty)[:NUM_PRESETS]
            return slots
        except Exception:
            pass
    return empty


def save_presets(slots: list):
    tmp = PRESETS_PATH.with_suffix('.tmp')
    tmp.write_text(json.dumps(slots, indent=2, ensure_ascii=False))
    tmp.replace(PRESETS_PATH)


# ---------------------------------------------------------------------------
# AI Backend: OpenAI API
# ---------------------------------------------------------------------------

def ai_generate_openai(topic: str, parent_names: list[str], bpp: int) -> dict:
    """Call OpenAI API to generate node names from a topic."""
    keys = load_apikeys()
    api_key = keys.get("openai_api_key", "") or os.environ.get("OPENAI_API_KEY", "")
    if not api_key:
        return {"error": "API key not set. Enter your OpenAI API key in the settings panel above."}

    prompt = _build_prompt(topic, parent_names, bpp)

    body = json.dumps({
        "model": "gpt-4o-mini",
        "temperature": 0.7,
        "messages": [
            {"role": "system", "content": "You are a creative naming assistant. Always respond with valid JSON only. No markdown, no code fences."},
            {"role": "user", "content": prompt}
        ]
    }).encode()

    req = Request(
        "https://api.openai.com/v1/chat/completions",
        data=body,
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {api_key}"
        }
    )

    try:
        with urlopen(req, timeout=30) as resp:
            data = json.loads(resp.read())
        content = data["choices"][0]["message"]["content"]
        return _parse_ai_response(content)
    except URLError as e:
        return {"error": f"OpenAI API error: {e}"}
    except Exception as e:
        return {"error": f"Failed: {e}"}


# ---------------------------------------------------------------------------
# AI Backend: Boricha (ChatGPT web via Safari automation)
# ---------------------------------------------------------------------------

def ai_generate_boricha(topic: str, parent_names: list[str], bpp: int) -> dict:
    """Send prompt to ChatGPT via Safari (Boricha bridge) and get response."""
    if not BORICHA_DIR.exists():
        return {"error": f"4Boricha not found at {BORICHA_DIR}"}

    prompt = _build_prompt(topic, parent_names, bpp)

    # Encode prompt for safe AppleScript/JS transport
    b64 = base64.b64encode(prompt.encode()).decode()

    # Send to ChatGPT via Safari
    send_script = f'''
    tell application "Safari"
        activate
        set targetTab to missing value
        repeat with w in every window
            repeat with t in every tab of w
                if URL of t contains "chatgpt.com" then
                    set targetTab to t
                    exit repeat
                end if
            end repeat
            if targetTab is not missing value then exit repeat
        end repeat
        if targetTab is missing value then
            return "ERROR:No ChatGPT tab in Safari"
        end if
        set current tab of (window 1) to targetTab
        do JavaScript "
            (function() {{
                var msg = atob('{b64}');
                var el = document.querySelector('#prompt-textarea');
                if (!el) return 'ERROR:No prompt textarea';
                el.focus();
                el.innerText = msg;
                el.dispatchEvent(new Event('input', {{bubbles:true}}));
                setTimeout(function() {{
                    var btn = document.querySelector('[data-testid=\\"send-button\\"]')
                           || document.querySelector('[aria-label=\\"Send prompt\\"]');
                    if (btn) btn.click();
                    else {{
                        el.dispatchEvent(new KeyboardEvent('keydown', {{key:'Enter',code:'Enter',bubbles:true}}));
                    }}
                }}, 300);
                return 'OK';
            }})()
        " in targetTab
    end tell
    '''

    result = subprocess.run(["osascript", "-e", send_script], capture_output=True, text=True, timeout=15)
    if "ERROR:" in (result.stdout + result.stderr):
        return {"error": result.stdout.strip() + result.stderr.strip()}

    # Wait for response to stabilize
    time.sleep(3)
    prev_text = ""
    stable_count = 0
    for _ in range(40):  # max ~60s
        time.sleep(1.5)

        # Check if still generating
        gen_script = '''
        tell application "Safari"
            set targetTab to missing value
            repeat with w in every window
                repeat with t in every tab of w
                    if URL of t contains "chatgpt.com" then
                        set targetTab to t
                        exit repeat
                    end if
                end repeat
                if targetTab is not missing value then exit repeat
            end repeat
            if targetTab is missing value then return "ERROR"
            do JavaScript "
                (function(){
                    var btn = document.querySelector('[data-testid=\\'stop-button\\']')
                           || document.querySelector('[aria-label=\\'Stop generating\\']')
                           || document.querySelector('[aria-label=\\'Stop streaming\\']')
                           || document.querySelector('button.rounded-full svg.animate-spin');
                    return btn ? 'GENERATING' : 'DONE';
                })()
            " in targetTab
        end tell
        '''
        gen_r = subprocess.run(["osascript", "-e", gen_script], capture_output=True, text=True, timeout=10)
        status = gen_r.stdout.strip()

        if status == "DONE":
            # Read response
            read_script = '''
            tell application "Safari"
                set targetTab to missing value
                repeat with w in every window
                    repeat with t in every tab of w
                        if URL of t contains "chatgpt.com" then
                            set targetTab to t
                            exit repeat
                        end if
                    end repeat
                    if targetTab is not missing value then exit repeat
                end repeat
                if targetTab is missing value then return "ERROR"
                do JavaScript "
                    (function(){
                        var msgs = document.querySelectorAll('[data-message-author-role=\\'assistant\\']');
                        if(!msgs.length) return '';
                        var last = msgs[msgs.length-1];
                        var txt = (last.querySelector('.markdown') || last).innerText;
                        return txt;
                    })()
                " in targetTab
            end tell
            '''
            read_r = subprocess.run(["osascript", "-e", read_script], capture_output=True, text=True, timeout=10)
            current_text = read_r.stdout.strip()

            if current_text == prev_text and current_text:
                stable_count += 1
                if stable_count >= 2:
                    return _parse_ai_response(current_text)
            else:
                stable_count = 0
                prev_text = current_text

    return {"error": "Timeout waiting for ChatGPT response"}


# ---------------------------------------------------------------------------
# Shared prompt builder & response parser
# ---------------------------------------------------------------------------

def _build_prompt(topic: str, parent_names: list[str], bpp: int) -> str:
    parent_list = "\n".join(f"  - parent {i}: \"{name}\"" for i, name in enumerate(parent_names))
    return f"""I have a network visualization with a center node and 5 parent nodes, each with {bpp} branch (child) nodes.

The main topic/theme is: "{topic}"

Current parent node names:
{parent_list}

Please generate creative, thematic names for ALL nodes. Return ONLY valid JSON (no markdown fences) in this exact format:
{{
  "groupTitle": "short group title for the whole network",
  "nodeNames": {{
    "5": "center node name",
    "0": "parent 1 name",
    "1": "parent 2 name",
    "2": "parent 3 name",
    "3": "parent 4 name",
    "4": "parent 5 name",
    "6": "parent0 branch1 name",
    "7": "parent0 branch2 name",
    ...continue for all {5 * bpp} branch nodes up to index {5 + 5*bpp}
  }}
}}

Rules:
- Names should be SHORT (1-3 words max, ideally under 15 characters)
- Names must be UPPERCASE (the renderer only supports uppercase)
- The center node should be the main/core concept
- Each parent should be a major subtopic
- Each branch under a parent should be a specific aspect of that parent's subtopic
- Branch indices: parent0 has {bpp} branches at indices 6-{5+bpp}, parent1 at {6+bpp}-{5+2*bpp}, etc.
- Be creative but keep names concise and relevant"""


def _extract_json_block(text: str) -> str | None:
    """Find the outermost { } block in text using brace counting."""
    start = text.find('{')
    if start == -1:
        return None
    depth = 0
    for i, ch in enumerate(text[start:], start):
        if ch == '{':
            depth += 1
        elif ch == '}':
            depth -= 1
            if depth == 0:
                return text[start:i+1]
    return None


def _parse_ai_response(text: str) -> dict:
    """Extract JSON from AI response text."""
    # Strategy 1: direct parse
    try:
        data = json.loads(text.strip())
        if "nodeNames" in data:
            return data
    except json.JSONDecodeError:
        pass

    # Strategy 2: strip markdown fences then brace-count extract
    stripped = re.sub(r'^```(?:json)?\s*', '', text.strip(), flags=re.MULTILINE)
    stripped = re.sub(r'\s*```$', '', stripped.strip(), flags=re.MULTILINE)
    try:
        data = json.loads(stripped.strip())
        if "nodeNames" in data:
            return data
    except json.JSONDecodeError:
        pass

    # Strategy 3: brace-counting extraction from raw text
    block = _extract_json_block(text)
    if block:
        try:
            data = json.loads(block)
            if "nodeNames" in data:
                return data
        except json.JSONDecodeError:
            pass

    return {"error": f"Could not parse AI response as JSON. Raw:\n{text[:500]}"}


# ---------------------------------------------------------------------------
# Stub data generator for new clusters
# ---------------------------------------------------------------------------

def _make_stub_data(cluster_id: str, title: str, center_color: list) -> dict:
    """Generate a minimal news-format JSON so a new cluster is immediately visible."""
    import random
    r, g, b = (center_color + [0.5, 0.5, 1.0])[:3]
    cat_names = ["Alpha", "Beta", "Gamma", "Delta"]
    cats = []
    for i, name in enumerate(cat_names):
        # Vary hue slightly per category
        cr = min(1.0, r + (i - 1.5) * 0.12)
        cg = min(1.0, g + (i - 1.5) * 0.08)
        cb = min(1.0, b + (i - 1.5) * 0.10)
        branches = []
        for j in range(3):
            branches.append({
                "id": f"{cluster_id}_{name.lower()}_{j}",
                "name": f"{name} {j+1}",
                "name_kr": f"{name} {j+1}",
                "summary_3d": f"{name} item {j+1}",
                "value": "",
                "trend": "stable",
                "score": random.randint(1, 5),
            })
        cats.append({
            "id": f"{cluster_id}_cat_{i}",
            "name": name,
            "name_kr": name,
            "summary_3d": name,
            "color": [round(max(0, min(1, cr)), 2),
                       round(max(0, min(1, cg)), 2),
                       round(max(0, min(1, cb)), 2)],
            "branches": branches,
        })
    return {
        "version": 1,
        "title": title,
        "title_kr": title,
        "lastUpdated": "",
        "center": {
            "id": f"{cluster_id}_center",
            "name": title,
            "name_kr": title,
            "summary_3d": title,
        },
        "categories": cats,
    }


# ---------------------------------------------------------------------------
# HTML + JS (Web UI)
# ---------------------------------------------------------------------------

HTML = r"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Pikaso Settings</title>
<style>
  :root {
    --bg: #0d1117;
    --surface: #161b27;
    --border: #1e2d40;
    --tron: #00e5ff;
    --tron-dim: rgba(0,229,255,0.30);
    --tron-glow: rgba(0,229,255,0.10);
    --tron-subtle: rgba(0,229,255,0.05);
    --red: #ff4560;
    --red-dim: rgba(255,69,96,0.30);
    --text: #d0e8f0;
    --text-dim: #5a7a8a;
    --radius: 8px;
    --gold: #f0c040;
    --gold-dim: rgba(240,192,64,0.25);
  }
  * { margin:0; padding:0; box-sizing:border-box; }
  body {
    font-family: 'SF Mono', 'Fira Code', 'Menlo', monospace;
    background: var(--bg);
    background-image:
      linear-gradient(rgba(0,229,255,0.025) 1px, transparent 1px),
      linear-gradient(90deg, rgba(0,229,255,0.025) 1px, transparent 1px);
    background-size: 40px 40px;
    color: var(--text);
    min-height: 100vh;
    padding: 0;
  }

  /* Header */
  .header {
    position: sticky; top: 0; z-index: 100;
    background: rgba(13,17,23,0.85);
    border-bottom: 1px solid var(--tron-dim);
    box-shadow: 0 1px 24px rgba(0,229,255,0.08);
    padding: 16px 32px;
    display: flex; align-items: center; justify-content: space-between;
    backdrop-filter: blur(16px);
  }
  .header h1 {
    font-size: 15px; font-weight: 600; letter-spacing: 4px;
    color: var(--tron); text-transform: uppercase;
    text-shadow: 0 0 18px rgba(0,229,255,0.6);
  }
  .header-actions { display: flex; gap: 10px; align-items: center; }
  .status {
    font-size: 11px; color: var(--text-dim);
    padding: 4px 10px; border-radius: 4px;
    background: var(--surface);
    transition: all 0.3s;
  }
  .status.saved { color: var(--tron); background: var(--tron-glow); }

  /* Buttons */
  .btn {
    font-family: inherit; font-size: 12px; font-weight: 500;
    padding: 7px 18px; border-radius: 5px;
    border: 1px solid var(--border); cursor: pointer;
    background: var(--surface); color: var(--text);
    transition: all 0.15s;
    letter-spacing: 1px; text-transform: uppercase;
  }
  .btn:hover { border-color: var(--tron-dim); color: var(--tron); }
  .btn:disabled { opacity: 0.4; cursor: not-allowed; }
  .btn-primary {
    background: linear-gradient(135deg, rgba(187,230,246,0.15), rgba(187,230,246,0.05));
    border-color: var(--tron-dim); color: var(--tron);
  }
  .btn-primary:hover {
    background: linear-gradient(135deg, rgba(187,230,246,0.25), rgba(187,230,246,0.10));
    box-shadow: 0 0 20px var(--tron-glow);
  }
  .btn-ai {
    background: linear-gradient(135deg, rgba(240,192,64,0.15), rgba(240,192,64,0.05));
    border-color: var(--gold-dim); color: var(--gold);
  }
  .btn-ai:hover {
    background: linear-gradient(135deg, rgba(240,192,64,0.25), rgba(240,192,64,0.10));
    box-shadow: 0 0 20px rgba(240,192,64,0.12);
  }

  /* Layout */
  .container {
    max-width: 720px; margin: 0 auto;
    padding: 24px 32px 80px;
  }

  /* Section */
  .section {
    margin-bottom: 20px;
    border: 1px solid var(--border);
    border-radius: var(--radius);
    overflow: hidden;
    background: var(--surface);
  }
  .section-header {
    padding: 12px 18px;
    font-size: 11px; font-weight: 600; letter-spacing: 2px;
    text-transform: uppercase; color: var(--tron);
    background: var(--tron-subtle);
    border-bottom: 1px solid var(--border);
    cursor: pointer; user-select: none;
    display: flex; justify-content: space-between; align-items: center;
    text-shadow: 0 0 10px rgba(0,229,255,0.4);
  }
  .section-header .chevron {
    transition: transform 0.2s;
    font-size: 10px; color: var(--text-dim);
  }
  .section-header.collapsed .chevron { transform: rotate(-90deg); }
  .section-body { padding: 14px 18px; }
  .section-body.hidden { display: none; }

  /* Row */
  .row {
    display: flex; align-items: center; gap: 12px;
    padding: 6px 0;
  }
  .row-label {
    flex: 0 0 160px;
    font-size: 12px; color: var(--text-dim);
    letter-spacing: 0.5px;
  }
  .row-control { flex: 1; display: flex; align-items: center; gap: 10px; }
  .row-value {
    flex: 0 0 56px; text-align: right;
    font-size: 12px; color: var(--text);
    font-variant-numeric: tabular-nums;
  }

  /* Inputs */
  input[type="text"], input[type="number"] {
    font-family: inherit; font-size: 13px;
    background: var(--bg); color: var(--text);
    border: 1px solid var(--border); border-radius: 4px;
    padding: 6px 10px; width: 100%;
    outline: none; transition: border-color 0.15s;
  }
  input[type="text"]:focus, input[type="number"]:focus {
    border-color: var(--tron-dim);
  }

  input[type="range"] {
    -webkit-appearance: none; width: 100%; height: 4px;
    background: var(--border); border-radius: 2px; outline: none;
  }
  input[type="range"]::-webkit-slider-thumb {
    -webkit-appearance: none; width: 14px; height: 14px;
    background: var(--tron); border-radius: 50%; cursor: pointer;
    box-shadow: 0 0 6px var(--tron-dim);
  }

  /* Toggle */
  .toggle {
    position: relative; width: 36px; height: 20px;
    background: var(--border); border-radius: 10px;
    cursor: pointer; transition: background 0.2s;
    flex-shrink: 0;
  }
  .toggle.on { background: var(--tron-dim); }
  .toggle::after {
    content: ''; position: absolute;
    top: 3px; left: 3px; width: 14px; height: 14px;
    background: var(--text-dim); border-radius: 50%;
    transition: all 0.2s;
  }
  .toggle.on::after {
    left: 19px; background: var(--tron);
    box-shadow: 0 0 8px var(--tron-dim);
  }

  /* Node name rows */
  .node-row {
    display: flex; align-items: center; gap: 8px;
    padding: 4px 0;
  }
  .node-idx {
    flex: 0 0 40px; font-size: 11px; color: var(--text-dim);
    text-align: center;
    background: var(--bg); border-radius: 4px; padding: 3px 0;
  }
  .node-desc {
    flex: 0 0 110px; font-size: 11px; color: var(--text-dim);
  }
  .node-input { flex: 1; }
  .node-input input { font-size: 12px; padding: 5px 8px; }
  .btn-xs {
    font-size: 10px; padding: 3px 8px; border-radius: 3px;
    background: transparent; border: 1px solid var(--border);
    color: var(--text-dim); cursor: pointer;
  }
  .btn-xs:hover { border-color: var(--red-dim); color: var(--red); }

  /* Keyboard shortcut hint */
  kbd {
    font-family: inherit; font-size: 10px;
    background: var(--bg); border: 1px solid var(--border);
    border-radius: 3px; padding: 1px 5px; color: var(--text-dim);
  }

  /* Branch group */
  .branch-group {
    margin-top: 10px; padding-top: 8px;
    border-top: 1px solid var(--border);
  }
  .branch-group:first-child { margin-top: 0; padding-top: 0; border-top: none; }
  .branch-group-header {
    display: flex; align-items: center; justify-content: space-between;
    padding: 2px 0 6px;
  }
  .branch-group-label {
    font-size: 10px; font-weight: 600; letter-spacing: 1.5px;
    text-transform: uppercase; color: var(--red); opacity: 0.7;
  }
  .btn-clear-group {
    font-size: 9px; padding: 2px 7px; border-radius: 3px;
    background: transparent; border: 1px solid var(--red-dim);
    color: var(--red); cursor: pointer; opacity: 0.6;
    letter-spacing: 0.5px; text-transform: uppercase;
    transition: all 0.15s;
  }
  .btn-clear-group:hover { opacity: 1; background: rgba(255,69,96,0.08); }
  .node-row.branch .node-idx {
    background: rgba(255,69,96,0.08); color: var(--red); opacity: 0.7;
  }
  .node-row.branch .node-desc { opacity: 0.6; }

  /* Clear all bar */
  .clear-all-bar {
    display: flex; justify-content: flex-end; margin-bottom: 12px;
  }
  .btn-clear-all {
    font-family: inherit; font-size: 10px; padding: 4px 12px;
    border-radius: 4px; background: transparent;
    border: 1px solid var(--red-dim); color: var(--red);
    cursor: pointer; letter-spacing: 1px; text-transform: uppercase;
    opacity: 0.7; transition: all 0.15s;
  }
  .btn-clear-all:hover { opacity: 1; background: rgba(255,69,96,0.08); }

  /* AI Generate panel */
  .ai-panel {
    margin-bottom: 14px; padding: 14px;
    border: 1px solid var(--gold-dim);
    border-radius: var(--radius);
    background: rgba(240,192,64,0.03);
  }
  .ai-panel-title {
    font-size: 11px; font-weight: 600; letter-spacing: 1.5px;
    text-transform: uppercase; color: var(--gold);
    margin-bottom: 10px;
  }
  .ai-row { display: flex; gap: 8px; align-items: center; margin-bottom: 8px; }
  .ai-row input[type="text"] { flex: 1; border-color: var(--gold-dim); }
  .ai-row input[type="text"]:focus { border-color: var(--gold); }
  .ai-row select {
    font-family: inherit; font-size: 12px;
    background: var(--bg); color: var(--text);
    border: 1px solid var(--gold-dim); border-radius: 4px;
    padding: 6px 8px; outline: none; cursor: pointer;
  }
  .ai-hint { font-size: 10px; color: var(--text-dim); line-height: 1.5; }

  /* API Key input */
  .api-key-row { display: flex; gap: 8px; align-items: center; margin-bottom: 10px; }
  .api-key-row label {
    flex: 0 0 auto; font-size: 11px; color: var(--gold); letter-spacing: 0.5px;
    opacity: 0.8;
  }
  .api-key-row input[type="password"],
  .api-key-row input[type="text"] {
    flex: 1; font-family: inherit; font-size: 12px;
    background: var(--bg); color: var(--text);
    border: 1px solid var(--gold-dim); border-radius: 4px;
    padding: 6px 10px; outline: none;
    transition: border-color 0.15s;
  }
  .api-key-row input:focus { border-color: var(--gold); }
  .api-key-row .btn-eye {
    font-size: 14px; padding: 4px 6px; border: none;
    background: transparent; color: var(--text-dim); cursor: pointer;
    transition: color 0.15s;
  }
  .api-key-row .btn-eye:hover { color: var(--gold); }
  .api-key-saved {
    font-size: 10px; color: var(--gold); opacity: 0.7;
    margin-left: 4px; transition: opacity 0.3s;
  }
  .ai-spinner {
    display: inline-block; width: 12px; height: 12px;
    border: 2px solid var(--gold-dim); border-top-color: var(--gold);
    border-radius: 50%; animation: spin 0.8s linear infinite;
    margin-right: 6px; vertical-align: middle;
  }
  @keyframes spin { to { transform: rotate(360deg); } }
  .ai-error { color: var(--red); font-size: 11px; margin-top: 6px; }

  /* Camera panel overlay */
  .cam-overlay {
    position: fixed; inset: 0; z-index: 300;
    background: rgba(13,17,23,0.75);
    backdrop-filter: blur(8px);
    display: flex; align-items: center; justify-content: center;
    opacity: 0; pointer-events: none;
    transition: opacity 0.22s;
  }
  .cam-overlay.open { opacity: 1; pointer-events: auto; }
  .cam-panel {
    width: 820px; max-height: 90vh;
    background: var(--surface);
    border: 1px solid var(--tron-dim);
    border-radius: 14px;
    box-shadow: 0 0 80px rgba(0,229,255,0.13);
    overflow: hidden;
    transform: translateY(24px) scale(0.98);
    transition: transform 0.22s;
    display: flex; flex-direction: column;
  }
  .cam-overlay.open .cam-panel { transform: translateY(0) scale(1); }

  .cam-panel-header {
    display: flex; align-items: center; justify-content: space-between;
    padding: 14px 22px;
    border-bottom: 1px solid var(--border);
    background: var(--tron-subtle);
    flex-shrink: 0;
  }
  .cam-panel-title {
    font-size: 12px; font-weight: 700; letter-spacing: 3px;
    text-transform: uppercase; color: var(--tron);
    text-shadow: 0 0 14px rgba(0,229,255,0.5);
  }
  .cam-panel-close {
    font-family: inherit; font-size: 20px; line-height: 1;
    background: transparent; border: none;
    color: var(--text-dim); cursor: pointer; transition: color 0.15s;
  }
  .cam-panel-close:hover { color: var(--tron); }

  /* Two-column layout: controls | preview */
  .cam-panel-content {
    display: flex; flex: 1; overflow: hidden;
  }
  .cam-panel-body {
    padding: 18px 22px; overflow-y: auto; flex: 1;
    border-right: 1px solid var(--border);
  }
  .cam-preview-col {
    flex: 0 0 240px; display: flex; flex-direction: column;
    align-items: center; justify-content: center;
    padding: 18px 16px; gap: 10px;
    background: rgba(13,17,23,0.4);
  }
  .cam-preview-label {
    font-size: 9px; letter-spacing: 1.5px; text-transform: uppercase;
    color: var(--tron); opacity: 0.5;
  }
  #camPreviewCanvas {
    border: 1px solid var(--tron-dim);
    border-radius: 8px;
    background: #080d12;
  }
  .cam-preview-legend {
    font-size: 9px; color: var(--text-dim); line-height: 1.8;
    text-align: left; width: 100%;
    padding: 8px 10px;
    background: rgba(0,229,255,0.03);
    border: 1px solid var(--border); border-radius: 6px;
  }
  .cam-preview-legend span { display: inline-block; width: 10px; height: 2px; vertical-align: middle; margin-right: 5px; border-radius: 1px; }

  .cam-section-title {
    font-size: 9px; font-weight: 700; letter-spacing: 2px;
    text-transform: uppercase; color: var(--tron); opacity: 0.6;
    margin: 16px 0 6px; padding-bottom: 4px;
    border-bottom: 1px solid var(--border);
  }
  .cam-section-title:first-child { margin-top: 0; }

  /* Cam row: label | slider | number-input */
  .cam-row {
    display: flex; align-items: center; gap: 8px; padding: 5px 0;
  }
  .cam-label {
    flex: 0 0 130px; font-size: 11px; color: #9ec8d8; line-height: 1.3;
  }
  .cam-label small { font-size: 9px; opacity: 0.7; display: block; color: #6a9aaa; }
  .cam-slider { flex: 1; }
  .cam-slider input[type="range"] {
    width: 100%;
  }
  .cam-num {
    flex: 0 0 60px;
    font-family: inherit; font-size: 11px;
    background: #0f1d2a; color: #e0f8ff;
    border: 1px solid rgba(0,229,255,0.3); border-radius: 4px;
    padding: 3px 6px; text-align: right;
    outline: none; transition: border-color 0.15s, box-shadow 0.15s;
    font-variant-numeric: tabular-nums;
    text-shadow: 0 0 6px rgba(0,229,255,0.4);
  }
  .cam-num:focus {
    border-color: var(--tron);
    box-shadow: 0 0 8px rgba(0,229,255,0.25);
  }

  .cam-hint {
    font-size: 9px; color: var(--text-dim); opacity: 0.55;
    margin-top: 14px; line-height: 1.7;
    border-top: 1px solid var(--border); padding-top: 10px;
  }
  .cam-panel-footer {
    display: flex; gap: 8px; justify-content: flex-end;
    padding: 12px 22px; border-top: 1px solid var(--border);
    background: rgba(13,17,23,0.45); flex-shrink: 0;
  }
  .btn-cam { color: var(--tron); border-color: var(--tron-dim); }
  .btn-cam:hover { background: rgba(0,229,255,0.08); }

  /* Preset bar */
  .preset-bar {
    display: flex; gap: 6px; align-items: center;
  }
  .preset-label {
    font-size: 10px; color: var(--text-dim); letter-spacing: 1px;
    text-transform: uppercase; margin-right: 2px;
  }
  .preset-slot {
    position: relative;
    display: flex; flex-direction: column; align-items: center;
    gap: 2px;
  }
  .preset-btn {
    font-family: inherit; font-size: 10px; font-weight: 600;
    letter-spacing: 1px; text-transform: uppercase;
    width: 48px; padding: 5px 0;
    border-radius: 4px; border: 1px solid var(--border);
    background: var(--surface); color: var(--text-dim);
    cursor: pointer; transition: all 0.15s;
    user-select: none;
  }
  .preset-btn.filled {
    border-color: var(--tron-dim); color: var(--tron);
    background: rgba(0,229,255,0.06);
    text-shadow: 0 0 8px rgba(0,229,255,0.4);
  }
  .preset-btn.filled:hover {
    background: rgba(0,229,255,0.12);
    box-shadow: 0 0 10px rgba(0,229,255,0.15);
  }
  .preset-btn:not(.filled):hover {
    border-color: var(--tron-dim); color: var(--tron);
  }
  .preset-btn.saving {
    border-color: var(--gold-dim) !important;
    color: var(--gold) !important;
    background: rgba(240,192,64,0.08) !important;
    box-shadow: 0 0 10px rgba(240,192,64,0.2) !important;
  }
  .preset-name {
    font-size: 8px; color: var(--text-dim);
    max-width: 48px; overflow: hidden;
    text-overflow: ellipsis; white-space: nowrap;
    text-align: center; letter-spacing: 0.3px;
    height: 10px;
  }
  .preset-name.filled { color: var(--tron); opacity: 0.7; }

  /* Preset delete button (top-right corner, shown on hover) */
  .preset-del {
    position: absolute; top: -5px; right: -5px;
    width: 14px; height: 14px; border-radius: 50%;
    background: var(--red); color: #fff;
    font-size: 8px; line-height: 14px; text-align: center;
    cursor: pointer; border: none;
    opacity: 0; transition: opacity 0.15s;
    z-index: 10; font-weight: 700;
    pointer-events: none;
  }
  .preset-slot:hover .preset-del {
    opacity: 1; pointer-events: auto;
  }
  .preset-del:hover {
    background: #ff1a35;
    box-shadow: 0 0 6px rgba(255,69,96,0.6);
  }

  /* Preset tooltip — below the slot */
  .preset-slot:hover .preset-tooltip {
    opacity: 1;
  }
  .preset-tooltip {
    position: absolute; top: calc(100% + 6px); left: 50%;
    transform: translateX(-50%);
    background: var(--surface); border: 1px solid var(--border);
    border-radius: 4px; padding: 4px 8px;
    font-size: 9px; color: var(--text-dim); white-space: nowrap;
    opacity: 0; transition: opacity 0.15s; pointer-events: none;
    z-index: 200;
  }
</style>
</head>
<body>

<div class="header">
  <h1 id="headerTitle">피카소 설정</h1>
  <div class="header-actions">
    <div class="preset-bar" id="presetBar"></div>
    <span class="status" id="status">Ready</span>
    <button class="btn" onclick="toggleLang()" id="langBtn" style="font-size:11px;padding:5px 10px;min-width:42px">한/EN</button>
    <button class="btn" onclick="openCamPanel()">⊹ Camera</button>
    <button class="btn" id="reloadBtn" onclick="reload()">새로고침</button>
    <button class="btn btn-primary" id="saveBtn" onclick="save()">저장 <kbd>Cmd+S</kbd></button>
  </div>
</div>

<!-- Camera Settings Overlay -->
<div class="cam-overlay" id="camOverlay" onclick="if(event.target===this)closeCamPanel()">
  <div class="cam-panel" id="camPanel"></div>
</div>

<div class="container" id="app"></div>

<script>
let cfg = {};
let aiGenerating = false;
let aiError = '';
let apiKeys = { openai_api_key: '' };
let apiKeyVisible = false;
let lang = localStorage.getItem('pikaso_lang') || 'ko';

// --- i18n ---
const T = {
  // Header
  'title':           { en:'Pikaso Settings',       ko:'피카소 설정' },
  'reload':          { en:'Reload',                 ko:'새로고침' },
  'save':            { en:'Save',                   ko:'저장' },
  // Sections
  'general':         { en:'General',                ko:'일반' },
  'nodes':           { en:'Node Names',             ko:'노드 이름' },
  'highlight':       { en:'Highlight / Leader Lines',ko:'하이라이트 / 리더 라인' },
  'labels':          { en:'Label Scale',            ko:'라벨 크기' },
  'branch':          { en:'Branch Layout (restart required)', ko:'가지 배치 (재시작 필요)' },
  'camera':          { en:'Camera / Zoom',          ko:'카메라 / 줌' },
  'clusters':        { en:'Cluster Management',     ko:'클러스터 관리' },
  // General
  'groupTitle':      { en:'Group Title',            ko:'그룹 제목' },
  // Highlight
  'enabled':         { en:'Enabled',                ko:'활성화' },
  'alpha':           { en:'Alpha',                  ko:'투명도' },
  'endUpOffset':     { en:'End Up Offset',          ko:'끝점 상단 오프셋' },
  'endFwdOffset':    { en:'End Fwd Offset',         ko:'끝점 전방 오프셋' },
  'startFwdOffset':  { en:'Start Fwd Offset',       ko:'시작점 전방 오프셋' },
  // Labels
  'baseScaleMul':    { en:'Base Scale Mul',         ko:'기본 크기 배수' },
  'branchScaleMul':  { en:'Branch Scale Mul',       ko:'가지 크기 배수' },
  'baseScaleMin':    { en:'Base Min',               ko:'기본 최소' },
  'baseScaleMax':    { en:'Base Max',               ko:'기본 최대' },
  'branchScaleMin':  { en:'Branch Min',             ko:'가지 최소' },
  'branchScaleMax':  { en:'Branch Max',             ko:'가지 최대' },
  // Branch Layout
  'branchesPerParent':{ en:'Branches / Parent',     ko:'부모당 가지 수' },
  'spreadDeg':       { en:'Spread (deg)',           ko:'펼침 각도(°)' },
  'rMin':            { en:'R Min',                  ko:'최소 반경' },
  'rMax':            { en:'R Max',                  ko:'최대 반경' },
  // Camera
  'maxDist':         { en:'Max Distance',           ko:'최대 거리' },
  'exitFocusDist':   { en:'Exit Focus Dist',        ko:'포커스 해제 거리' },
  'motherZoom':      { en:'Mother Zoom',            ko:'원거리 줌 전환' },
  // Cluster fields
  'clId':            { en:'ID',                     ko:'ID' },
  'clTitle':         { en:'Title',                  ko:'제목' },
  'clDataFile':      { en:'Data File',              ko:'데이터 파일' },
  'clAutoOffset':    { en:'Auto Offset',            ko:'자동 배치' },
  'clLiveReload':    { en:'Live Reload',            ko:'실시간 갱신' },
  'clFetchScript':   { en:'Fetch Script',           ko:'수집 스크립트' },
  'clSize':          { en:'Cluster Size',           ko:'클러스터 크기' },
  'clRemove':        { en:'Remove',                 ko:'삭제' },
  'clAdd':           { en:'+ Add Cluster',          ko:'+ 클러스터 추가' },
  'clSave':          { en:'Save Clusters',          ko:'클러스터 저장' },
  // AI
  'aiTitle':         { en:'AI Auto-Generate Names', ko:'AI 이름 자동 생성' },
  'aiGenerate':      { en:'Generate',               ko:'생성' },
  'aiGenerating':    { en:'Generating...',          ko:'생성 중...' },
  'aiHint':          { en:'Enter a topic and AI will name all nodes thematically.', ko:'주제를 입력하면 AI가 노드 이름을 자동 생성합니다.' },
  'aiBoricha':       { en:'Boricha mode: needs Safari with chatgpt.com open.', ko:'보리차 모드: Safari에 chatgpt.com이 열려 있어야 합니다.' },
  'aiTopic':         { en:'Enter topic (e.g. Machine Learning, Solar System...)', ko:'주제 입력 (예: 인공지능, 태양계, 음악 장르...)' },
  'clearAll':        { en:'✕ Clear All',            ko:'✕ 전체 삭제' },
  'clearAllConfirm': { en:'Clear ALL node names and group title?', ko:'모든 노드 이름과 그룹 제목을 삭제할까요?' },
  'clear':           { en:'✕ Clear',                ko:'✕ 삭제' },
  // Node names
  'center':          { en:'Center',                 ko:'중심' },
};
function t(key) { return (T[key] && T[key][lang]) || (T[key] && T[key]['en']) || key; }
function toggleLang() {
  lang = lang === 'ko' ? 'en' : 'ko';
  localStorage.setItem('pikaso_lang', lang);
  updateUI();
  renderPresetBar();
}

// --- Data binding ---

function slider(sectionKey, key, label, min, max, step) {
  step = step || 0.001;
  const val = getNestedVal(cfg, sectionKey, key);
  return `
    <div class="row">
      <div class="row-label">${label}</div>
      <div class="row-control">
        <input type="range" min="${min}" max="${max}" step="${step}"
               value="${val}"
               oninput="setVal('${sectionKey}','${key}',parseFloat(this.value)); updateUI()">
      </div>
      <div class="row-value">${Number(val).toFixed(3)}</div>
    </div>`;
}

function stepper(sectionKey, key, label, min, max) {
  const val = getNestedVal(cfg, sectionKey, key);
  return `
    <div class="row">
      <div class="row-label">${label}</div>
      <div class="row-control" style="gap:6px">
        <button class="btn-xs" onclick="stepVal('${sectionKey}','${key}',-1,${min},${max})">-</button>
        <span style="font-size:13px;min-width:30px;text-align:center">${val}</span>
        <button class="btn-xs" onclick="stepVal('${sectionKey}','${key}',1,${min},${max})">+</button>
      </div>
      <div class="row-value"></div>
    </div>`;
}

function toggle(sectionKey, key, label) {
  const val = getNestedVal(cfg, sectionKey, key);
  return `
    <div class="row">
      <div class="row-label">${label}</div>
      <div class="row-control">
        <div class="toggle ${val ? 'on' : ''}"
             onclick="setVal('${sectionKey}','${key}',!getNestedVal(cfg,'${sectionKey}','${key}')); updateUI()"></div>
      </div>
      <div class="row-value"></div>
    </div>`;
}

function textField(key, label, placeholder) {
  const val = cfg[key] || '';
  return `
    <div class="row">
      <div class="row-label">${label}</div>
      <div class="row-control">
        <input type="text" value="${escHtml(val)}" placeholder="${placeholder || ''}"
               onchange="cfg['${key}']=this.value; markDirty()">
      </div>
      <div class="row-value"></div>
    </div>`;
}

function getNestedVal(obj, section, key) {
  if (!section) return obj[key];
  return (obj[section] || {})[key];
}

function setVal(section, key, val) {
  if (!section) { cfg[key] = val; }
  else {
    if (!cfg[section]) cfg[section] = {};
    cfg[section][key] = val;
  }
  markDirty();
}

function stepVal(section, key, delta, min, max) {
  let v = getNestedVal(cfg, section, key) + delta;
  v = Math.max(min, Math.min(max, v));
  setVal(section, key, v);
  updateUI();
}

function escHtml(s) {
  return String(s).replace(/&/g,'&amp;').replace(/"/g,'&quot;').replace(/</g,'&lt;');
}

let dirty = false;
function markDirty() { dirty = true; }

// --- Camera Panel ---

const CAM_DEFS = {
  initYaw: 0.45, initPitch: 0.25, initDist: 14.0,
  spinSpeed: 0.15, pitchSway: 0.03, flyDuration: 0.85,
  camOffsetX: 0.0, camOffsetY: 0.0, camOffsetZ: 0.0,
  maxDist: 120, exitFocusDist: 60, motherZoom: 45
};
const CAM_PARAMS = [
  { key:'initYaw',       label:'Start Yaw',        sub:'horizontal angle (rad)',  min:-3.14, max:3.14, step:0.01,  preview:'yaw'      },
  { key:'initPitch',     label:'Start Pitch',       sub:'vertical angle (rad)',    min:-1.2,  max:1.2,  step:0.01,  preview:'pitch'    },
  { key:'initDist',      label:'Distance',          sub:'from center (units)',     min:1,     max:120,  step:0.5,   preview:'dist'     },
  { key:'spinSpeed',     label:'Spin Speed',        sub:'auto-rotate (rad/s)',     min:0,     max:1.0,  step:0.005, preview:'spin'     },
  { key:'pitchSway',     label:'Pitch Sway',        sub:'up/down wobble amp.',     min:0,     max:0.2,  step:0.002, preview:'sway'     },
  { key:'flyDuration',   label:'Fly Duration',      sub:'node click transition (s)',min:0.1, max:3.0,  step:0.05,  preview:'fly'      },
  { key:'camOffsetX',    label:'Offset X',          sub:'world-space bias',        min:-20,   max:20,   step:0.1,   preview:'offsetX'  },
  { key:'camOffsetY',    label:'Offset Y',          sub:'world-space bias',        min:-20,   max:20,   step:0.1,   preview:'offsetY'  },
  { key:'camOffsetZ',    label:'Offset Z',          sub:'world-space bias',        min:-20,   max:20,   step:0.1,   preview:'offsetZ'  },
  { key:'maxDist',       label:'Max Distance',      sub:'zoom limit',              min:10,    max:500,  step:1,     preview:null       },
  { key:'exitFocusDist', label:'Exit Focus Dist',   sub:'unfocus threshold',       min:5,     max:200,  step:1,     preview:null       },
  { key:'motherZoom',    label:'Mother Zoom',       sub:'title fade-in dist',      min:5,     max:200,  step:1,     preview:null       },
];

// Sections grouping
const CAM_SECTIONS = [
  { title: 'Initial Position (on restart)',  keys: ['initYaw','initPitch','initDist'] },
  { title: 'Rotation',                       keys: ['spinSpeed','pitchSway'] },
  { title: 'Transition',                     keys: ['flyDuration'] },
  { title: 'Position Offset (hot-reload)',   keys: ['camOffsetX','camOffsetY','camOffsetZ'] },
  { title: 'Zoom',                           keys: ['maxDist','exitFocusDist','motherZoom'] },
];

function camGet(key) {
  return (cfg.camera && cfg.camera[key] !== undefined)
    ? cfg.camera[key]
    : CAM_DEFS[key];
}
function camSet(key, val, p) {
  const clamped = Math.max(p.min, Math.min(p.max, Number(val)));
  if (!cfg.camera) cfg.camera = {};
  cfg.camera[key] = clamped;
  markDirty();
  // sync sibling slider/input without full re-render
  const slider = document.getElementById('cs_' + key);
  const numIn  = document.getElementById('cn_' + key);
  const places = p.step < 0.01 ? 3 : (p.step < 0.1 ? 2 : (p.step < 1 ? 1 : 0));
  if (slider) slider.value = clamped;
  if (numIn && document.activeElement !== numIn)
    numIn.value = clamped.toFixed(places);
  updateCamPreview();
}

function camRowHTML(p) {
  const val = camGet(p.key);
  const places = p.step < 0.01 ? 3 : (p.step < 0.1 ? 2 : (p.step < 1 ? 1 : 0));
  return `
    <div class="cam-row">
      <div class="cam-label">${p.label}<small>${p.sub}</small></div>
      <div class="cam-slider">
        <input type="range" id="cs_${p.key}" min="${p.min}" max="${p.max}" step="${p.step}" value="${val}"
               oninput="camSet('${p.key}', this.value, CAM_PARAMS.find(x=>x.key==='${p.key}'))">
      </div>
      <input type="number" class="cam-num" id="cn_${p.key}"
             min="${p.min}" max="${p.max}" step="${p.step}"
             value="${Number(val).toFixed(places)}"
             onchange="camSet('${p.key}', this.value, CAM_PARAMS.find(x=>x.key==='${p.key}'))">
    </div>`;
}

function renderCamPanel() {
  const panel = document.getElementById('camPanel');
  if (!panel) return;

  let bodyHTML = '';
  for (const sec of CAM_SECTIONS) {
    bodyHTML += `<div class="cam-section-title">${sec.title}</div>`;
    for (const key of sec.keys) {
      const p = CAM_PARAMS.find(x => x.key === key);
      if (p) bodyHTML += camRowHTML(p);
    }
  }
  bodyHTML += `
    <div class="cam-hint">
      <b>V key</b> in app → toggle SIDE ↔ LOCK mode &nbsp;|&nbsp;
      <b>Initial Position</b> takes effect on app restart &nbsp;|&nbsp;
      <b>Offset / Spin / Sway</b> are hot-reloaded instantly
    </div>`;

  panel.innerHTML = `
    <div class="cam-panel-header">
      <div class="cam-panel-title">Camera Settings</div>
      <button class="cam-panel-close" onclick="closeCamPanel()">✕</button>
    </div>
    <div class="cam-panel-content">
      <div class="cam-panel-body">${bodyHTML}</div>
      <div class="cam-preview-col">
        <div class="cam-preview-label">Live Preview</div>
        <canvas id="camPreviewCanvas" width="216" height="216"></canvas>
        <div class="cam-preview-legend">
          <div><span style="background:#00e5ff"></span>Orbit / sweep</div>
          <div><span style="background:#f0c040"></span>Camera + trail</div>
          <div><span style="background:#ff4560"></span>Center node</div>
          <div><span style="background:rgba(0,229,255,0.35)"></span>Pitch arc / cone</div>
        </div>
      </div>
    </div>
    <div class="cam-panel-footer">
      <button class="btn" onclick="camReset()">Reset Defaults</button>
      <button class="btn btn-primary btn-cam" onclick="saveCamAndClose()">Save & Apply</button>
    </div>`;

  startCamPreview();
}

// ---- Preview Canvas Animation ----
let _camPreviewRAF = null;
let _camPreviewT = 0;
// Ring buffer for camera trail (top-down + side)
const TRAIL_LEN = 28;
let _trailTop = [];   // [{x,y}]
let _trailSide = [];  // [{x,y}]

function stopCamPreview() {
  if (_camPreviewRAF) { cancelAnimationFrame(_camPreviewRAF); _camPreviewRAF = null; }
}

function startCamPreview() {
  stopCamPreview();
  _camPreviewT = 0;
  _trailTop = [];
  _trailSide = [];
  let last = null;
  function frame(ts) {
    if (!document.getElementById('camPreviewCanvas')) { stopCamPreview(); return; }
    if (last !== null) _camPreviewT += (ts - last) / 1000;
    last = ts;
    drawCamPreview(_camPreviewT);
    _camPreviewRAF = requestAnimationFrame(frame);
  }
  _camPreviewRAF = requestAnimationFrame(frame);
}

function updateCamPreview() {
  // Clear trail when params change so it doesn't smear across positions
  _trailTop = [];
  _trailSide = [];
}

function drawCamPreview(t) {
  const canvas = document.getElementById('camPreviewCanvas');
  if (!canvas) return;
  const ctx = canvas.getContext('2d');
  const W = canvas.width, H = canvas.height;

  // Read current params
  const spin    = camGet('spinSpeed');
  const pitch   = camGet('initPitch');   // -1.2 .. 1.2
  const dist    = camGet('initDist');    // 1..120
  const sway    = camGet('pitchSway');
  const offX    = camGet('camOffsetX');
  const offY    = camGet('camOffsetY');

  // ── Preview spin is AMPLIFIED so motion is always visible ──
  // Even at spin=0.05 the preview runs fast enough to see
  const previewSpin = (spin >= 0 ? 1 : -1) * Math.max(0.55, Math.abs(spin) * 3.5);

  // Map dist to pixel radius (max 120 → 78px)
  const maxPx = 78;
  const r = Math.max(14, Math.min(maxPx, (dist / 120) * maxPx));

  // Current yaw angle (using amplified preview speed)
  const yaw = t * previewSpin;

  // Pitch sway: amplify for visibility too
  const swayAmp = Math.max(sway, sway > 0.001 ? 0.06 : 0);
  const curPitch = pitch + Math.sin(t * 1.4) * swayAmp;
  const cosPitch = Math.cos(curPitch);
  const sinPitch = Math.sin(curPitch);

  // Camera world position
  const camX = Math.cos(yaw) * r * cosPitch;
  const camZ = Math.sin(yaw) * r * cosPitch;
  const camY = sinPitch * r;

  // ── Panel geometry ──
  const panW = W / 2;
  const tcx = panW / 2,       tcy = H / 2;    // top-down center
  const scx = panW + panW / 2, scy = H / 2;   // side center

  // Camera pixel positions
  const ox = offX * 2, oy = offY * 2;
  const cx_t = tcx + ox + camX;
  const cy_t = tcy - oy + camZ;
  const hDist = Math.sqrt(camX * camX + camZ * camZ);
  const side_cx = scx + hDist * (Math.cos(yaw) >= 0 ? 1 : -1);
  const side_cy = scy - camY;

  // ── Update trail ring buffers ──
  _trailTop.push({x: cx_t, y: cy_t});
  _trailSide.push({x: side_cx, y: side_cy});
  if (_trailTop.length > TRAIL_LEN)  _trailTop.shift();
  if (_trailSide.length > TRAIL_LEN) _trailSide.shift();

  // ── Pulse parameters ──
  const pulse = 0.5 + 0.5 * Math.sin(t * 5.5);       // 0..1 fast pulse
  const slowPulse = 0.5 + 0.5 * Math.sin(t * 2.2);   // slower glow

  // ── Clear ──
  ctx.clearRect(0, 0, W, H);
  ctx.fillStyle = '#080d12';
  ctx.fillRect(0, 0, W, H);

  // ── Panel divider ──
  ctx.strokeStyle = 'rgba(0,229,255,0.15)';
  ctx.lineWidth = 1;
  ctx.setLineDash([3, 4]);
  ctx.beginPath(); ctx.moveTo(panW, 6); ctx.lineTo(panW, H - 6); ctx.stroke();
  ctx.setLineDash([]);

  // ── Panel labels ──
  ctx.font = '8px monospace';
  ctx.fillStyle = 'rgba(0,229,255,0.4)';
  ctx.textAlign = 'center';
  ctx.fillText('TOP', panW / 2, 12);
  ctx.fillText('SIDE', panW + panW / 2, 12);

  // ════════════════════════════════
  //  TOP-DOWN VIEW (left panel)
  // ════════════════════════════════

  // ── Animated dashed orbit ring (dashes move along ring) ──
  const dashOffset = (t * previewSpin * r) % 6;
  ctx.save();
  ctx.translate(tcx + ox, tcy - oy);
  ctx.beginPath();
  ctx.arc(0, 0, r, 0, Math.PI * 2);
  ctx.strokeStyle = `rgba(0,229,255,${0.10 + slowPulse * 0.08})`;
  ctx.lineWidth = 1;
  ctx.setLineDash([3, 3]);
  ctx.lineDashOffset = -dashOffset;
  ctx.stroke();
  ctx.setLineDash([]);
  ctx.restore();

  // ── Swept arc (last ~120° behind camera, fades) ──
  {
    const sweepEnd = yaw;
    const sweepLen = Math.PI * 0.65;
    const sweepStart = sweepEnd - (spin >= 0 ? sweepLen : -sweepLen);
    const grad = ctx.createConicalGradient
      ? null : null; // fallback: simple stroke
    ctx.beginPath();
    ctx.arc(tcx + ox, tcy - oy, r, sweepStart, sweepEnd, spin < 0);
    ctx.strokeStyle = `rgba(0,229,255,${0.28 + pulse * 0.12})`;
    ctx.lineWidth = 2;
    ctx.stroke();
  }

  // ── Trail dots (top-down) ──
  for (let i = 0; i < _trailTop.length; i++) {
    const age = i / _trailTop.length;        // 0=oldest, 1=newest
    const alpha = age * age * 0.7;
    const tr = 1.5 + age * 2.5;
    ctx.beginPath();
    ctx.arc(_trailTop[i].x, _trailTop[i].y, tr, 0, Math.PI * 2);
    ctx.fillStyle = `rgba(240,192,64,${alpha})`;
    ctx.fill();
  }

  // ── Center node glow ──
  const cng = ctx.createRadialGradient(tcx+ox, tcy-oy, 0, tcx+ox, tcy-oy, 10);
  cng.addColorStop(0, `rgba(255,69,96,${0.5 + slowPulse * 0.3})`);
  cng.addColorStop(1, 'rgba(255,69,96,0)');
  ctx.beginPath();
  ctx.arc(tcx + ox, tcy - oy, 10, 0, Math.PI * 2);
  ctx.fillStyle = cng;
  ctx.fill();
  ctx.beginPath();
  ctx.arc(tcx + ox, tcy - oy, 4.5, 0, Math.PI * 2);
  ctx.fillStyle = '#ff4560';
  ctx.fill();

  // ── Pentagon nodes ──
  for (let i = 0; i < 5; i++) {
    const a = (i / 5) * Math.PI * 2 - Math.PI / 2;
    const nr = r * 0.4;
    const nx = tcx + ox + Math.cos(a) * nr;
    const ny = tcy - oy + Math.sin(a) * nr;
    ctx.beginPath();
    ctx.arc(nx, ny, 2.5, 0, Math.PI * 2);
    ctx.fillStyle = `rgba(0,229,255,${0.35 + slowPulse * 0.2})`;
    ctx.fill();
  }

  // ── View direction line ──
  const dirAngle = Math.atan2(tcy - oy - cy_t, tcx + ox - cx_t);
  ctx.beginPath();
  ctx.moveTo(cx_t, cy_t);
  ctx.lineTo(tcx + ox, tcy - oy);
  ctx.strokeStyle = `rgba(240,192,64,${0.35 + pulse * 0.2})`;
  ctx.lineWidth = 1;
  ctx.stroke();

  // ── View cone (animated fill pulsing) ──
  const coneAngle = 0.52;
  ctx.beginPath();
  ctx.moveTo(cx_t, cy_t);
  ctx.arc(cx_t, cy_t, 22, dirAngle - coneAngle, dirAngle + coneAngle);
  ctx.closePath();
  ctx.fillStyle = `rgba(0,229,255,${0.04 + pulse * 0.06})`;
  ctx.fill();
  ctx.strokeStyle = `rgba(0,229,255,${0.15 + pulse * 0.15})`;
  ctx.lineWidth = 0.8;
  ctx.stroke();

  // ── Camera dot glow (top-down) ──
  const camGrad = ctx.createRadialGradient(cx_t, cy_t, 0, cx_t, cy_t, 10 + pulse * 4);
  camGrad.addColorStop(0, `rgba(240,192,64,${0.5 + pulse * 0.3})`);
  camGrad.addColorStop(1, 'rgba(240,192,64,0)');
  ctx.beginPath();
  ctx.arc(cx_t, cy_t, 10 + pulse * 4, 0, Math.PI * 2);
  ctx.fillStyle = camGrad;
  ctx.fill();

  ctx.beginPath();
  ctx.arc(cx_t, cy_t, 4 + pulse * 1.2, 0, Math.PI * 2);
  ctx.fillStyle = '#f0c040';
  ctx.fill();
  ctx.strokeStyle = `rgba(255,220,80,${0.6 + pulse * 0.4})`;
  ctx.lineWidth = 1.5;
  ctx.stroke();

  // ── Spin speed label ──
  ctx.font = `bold 9px monospace`;
  ctx.fillStyle = `rgba(0,229,255,${0.4 + pulse * 0.25})`;
  ctx.textAlign = 'center';
  ctx.fillText(`${spin.toFixed(2)} r/s`, tcx + ox, tcy - oy - r - 6);

  // ── Direction arrow on orbit ring ──
  const arrowA = yaw + (previewSpin >= 0 ? 0.45 : -0.45);
  const ax = tcx + ox + Math.cos(arrowA) * (r + 5);
  const ay = tcy - oy + Math.sin(arrowA) * (r + 5);
  const arrowLen = 7;
  const perpA = arrowA + (previewSpin >= 0 ? -1.1 : 1.1);
  ctx.beginPath();
  ctx.moveTo(ax, ay);
  ctx.lineTo(ax + Math.cos(perpA) * arrowLen, ay + Math.sin(perpA) * arrowLen);
  ctx.strokeStyle = `rgba(0,229,255,${0.5 + pulse * 0.4})`;
  ctx.lineWidth = 2;
  ctx.stroke();

  // ════════════════════════════════
  //  SIDE VIEW (right panel)
  // ════════════════════════════════

  // ── Ground line ──
  ctx.beginPath();
  ctx.moveTo(panW + 6, scy);
  ctx.lineTo(W - 6, scy);
  ctx.strokeStyle = 'rgba(0,229,255,0.08)';
  ctx.lineWidth = 1;
  ctx.stroke();

  // ── Animated orbit ring (side) ──
  ctx.save();
  ctx.translate(scx, scy);
  ctx.beginPath();
  ctx.arc(0, 0, r, 0, Math.PI * 2);
  ctx.strokeStyle = `rgba(0,229,255,${0.08 + slowPulse * 0.07})`;
  ctx.lineWidth = 1;
  ctx.setLineDash([3, 3]);
  ctx.lineDashOffset = -dashOffset;
  ctx.stroke();
  ctx.setLineDash([]);
  ctx.restore();

  // ── Pitch sweep arc (animated, shows sway range) ──
  const pitchSwing = swayAmp > 0.001 ? swayAmp : 0.01;
  const pitchArcR = r * 0.38;

  if (swayAmp > 0.005) {
    // Sway range band
    ctx.beginPath();
    ctx.arc(scx, scy, pitchArcR,
      -Math.PI / 2 - pitch - swayAmp,
      -Math.PI / 2 - pitch + swayAmp);
    ctx.strokeStyle = `rgba(0,229,255,${0.10 + slowPulse * 0.08})`;
    ctx.lineWidth = 4;
    ctx.stroke();
  }

  // Active pitch arc
  ctx.beginPath();
  const pitchEnd = -Math.PI / 2;
  const pitchStart = pitchEnd - curPitch;
  ctx.arc(scx, scy, pitchArcR, Math.min(pitchStart, pitchEnd), Math.max(pitchStart, pitchEnd));
  ctx.strokeStyle = `rgba(0,229,255,${0.4 + pulse * 0.2})`;
  ctx.lineWidth = 2;
  ctx.stroke();

  // Pitch tick on arc endpoint
  const pitchTipAngle = -Math.PI / 2 - curPitch;
  const ptx = scx + Math.cos(pitchTipAngle) * pitchArcR;
  const pty = scy + Math.sin(pitchTipAngle) * pitchArcR;
  ctx.beginPath();
  ctx.arc(ptx, pty, 2.5, 0, Math.PI * 2);
  ctx.fillStyle = `rgba(0,229,255,${0.6 + pulse * 0.4})`;
  ctx.fill();

  // ── Trail dots (side) ──
  for (let i = 0; i < _trailSide.length; i++) {
    const age = i / _trailSide.length;
    const alpha = age * age * 0.65;
    const tr = 1.5 + age * 2.5;
    ctx.beginPath();
    ctx.arc(_trailSide[i].x, _trailSide[i].y, tr, 0, Math.PI * 2);
    ctx.fillStyle = `rgba(240,192,64,${alpha})`;
    ctx.fill();
  }

  // ── Center node (side) ──
  const cng2 = ctx.createRadialGradient(scx, scy, 0, scx, scy, 10);
  cng2.addColorStop(0, `rgba(255,69,96,${0.5 + slowPulse * 0.3})`);
  cng2.addColorStop(1, 'rgba(255,69,96,0)');
  ctx.beginPath();
  ctx.arc(scx, scy, 10, 0, Math.PI * 2);
  ctx.fillStyle = cng2;
  ctx.fill();
  ctx.beginPath();
  ctx.arc(scx, scy, 4.5, 0, Math.PI * 2);
  ctx.fillStyle = '#ff4560';
  ctx.fill();

  // ── View direction line (side) ──
  ctx.beginPath();
  ctx.moveTo(side_cx, side_cy);
  ctx.lineTo(scx, scy);
  ctx.strokeStyle = `rgba(240,192,64,${0.35 + pulse * 0.2})`;
  ctx.lineWidth = 1;
  ctx.stroke();

  // ── Camera dot glow (side) ──
  const camGrad2 = ctx.createRadialGradient(side_cx, side_cy, 0, side_cx, side_cy, 10 + pulse * 4);
  camGrad2.addColorStop(0, `rgba(240,192,64,${0.5 + pulse * 0.3})`);
  camGrad2.addColorStop(1, 'rgba(240,192,64,0)');
  ctx.beginPath();
  ctx.arc(side_cx, side_cy, 10 + pulse * 4, 0, Math.PI * 2);
  ctx.fillStyle = camGrad2;
  ctx.fill();

  ctx.beginPath();
  ctx.arc(side_cx, side_cy, 4 + pulse * 1.2, 0, Math.PI * 2);
  ctx.fillStyle = '#f0c040';
  ctx.fill();
  ctx.strokeStyle = `rgba(255,220,80,${0.6 + pulse * 0.4})`;
  ctx.lineWidth = 1.5;
  ctx.stroke();

  // ── Height label ──
  if (Math.abs(camY) > 3) {
    ctx.fillStyle = `rgba(0,229,255,${0.45 + pulse * 0.15})`;
    ctx.font = '8px monospace';
    ctx.textAlign = 'left';
    ctx.fillText(`h ${camY.toFixed(1)}`, side_cx + 7, side_cy - 2);
  }

  // ── Pitch label ──
  ctx.font = '8px monospace';
  ctx.fillStyle = `rgba(0,229,255,${0.4 + pulse * 0.2})`;
  ctx.textAlign = 'center';
  ctx.fillText(`p ${curPitch.toFixed(2)}`, scx, scy + r + 13);
}

function openCamPanel() {
  renderCamPanel();
  document.getElementById('camOverlay').classList.add('open');
}
function closeCamPanel() {
  stopCamPreview();
  document.getElementById('camOverlay').classList.remove('open');
}
async function saveCamAndClose() {
  await save();
  closeCamPanel();
  showStatus('Camera settings saved');
}
function camReset() {
  cfg.camera = Object.assign({}, cfg.camera || {}, CAM_DEFS);
  markDirty();
  renderCamPanel(); // full re-render to reset all sliders
}

// Close on Escape
document.addEventListener('keydown', e => {
  if (e.key === 'Escape') closeCamPanel();
});

// --- Presets ---

let presets = [null, null, null, null, null]; // 5 slots

function renderPresetBar() {
  const bar = document.getElementById('presetBar');
  if (!bar) return;
  let html = '<span class="preset-label">Preset</span>';
  for (let i = 0; i < 5; i++) {
    const p = presets[i];
    const filled = p !== null;
    const label = filled ? (p.name ? p.name.slice(0,6) : `P${i+1}`) : `${i+1}`;
    const shortName = filled && p.name ? p.name.slice(0, 8) : '';
    const hint = filled
      ? 'Click: Load · Dbl-click: Save'
      : 'Dbl-click: Save here';
    html += `
      <div class="preset-slot">
        <button class="preset-btn ${filled ? 'filled' : ''}" id="pBtn${i}"
                onclick="presetLoad(${i})"
                ondblclick="presetSave(${i})">${escHtml(label)}</button>
        ${filled ? `<button class="preset-del" onclick="presetDelete(${i})" title="Delete">✕</button>` : ''}
        <div class="preset-name ${filled ? 'filled' : ''}">${escHtml(shortName)}</div>
        <div class="preset-tooltip">${hint}</div>
      </div>`;
  }
  bar.innerHTML = html;
}

async function loadPresets() {
  try {
    const r = await fetch('/api/presets');
    presets = await r.json();
  } catch(e) { presets = [null,null,null,null,null]; }
  renderPresetBar();
}

async function presetSave(i) {
  const name = (cfg.groupTitle || '').trim() || `Preset ${i+1}`;
  presets[i] = { name, config: JSON.parse(JSON.stringify(cfg)) };
  const btn = document.getElementById(`pBtn${i}`);
  if (btn) btn.classList.add('saving');
  try {
    await fetch('/api/presets', {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify(presets)
    });
    renderPresetBar();
    showStatus(`Saved → Preset ${i+1}: ${name}`);
  } catch(e) { showStatus('Preset save failed', true); }
  setTimeout(() => { const b = document.getElementById(`pBtn${i}`); if(b) b.classList.remove('saving'); }, 600);
}

function presetLoad(i) {
  const p = presets[i];
  if (!p) return;
  cfg = JSON.parse(JSON.stringify(p.config));
  markDirty();
  updateUI();
  showStatus(`Loaded: ${p.name || 'Preset ' + (i+1)}`);
}

async function presetDelete(i) {
  if (!presets[i]) return;
  presets[i] = null;
  try {
    await fetch('/api/presets', {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify(presets)
    });
    renderPresetBar();
    showStatus(`Preset ${i+1} deleted`);
  } catch(e) { showStatus('Delete failed', true); }
}

// --- API Key management ---

async function loadApiKeys() {
  try {
    const r = await fetch('/api/apikeys');
    apiKeys = await r.json();
  } catch(e) { apiKeys = { openai_api_key: '' }; }
}

async function saveApiKey(val) {
  apiKeys.openai_api_key = val.trim();
  try {
    await fetch('/api/apikeys', {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify(apiKeys)
    });
    showStatus('API key saved');
  } catch(e) { showStatus('Key save failed', true); }
}

function toggleKeyVisibility() {
  apiKeyVisible = !apiKeyVisible;
  updateUI();
  // Re-focus the input
  setTimeout(() => {
    const el = document.getElementById('apiKeyInput');
    if (el) el.focus();
  }, 50);
}

// --- AI Generate ---

function aiPanelHTML() {
  const btnLabel = aiGenerating
    ? '<span class="ai-spinner"></span>' + t('aiGenerating')
    : t('aiGenerate');

  return `
    <div class="ai-panel">
      <div class="ai-panel-title">${t('aiTitle')}</div>
      <div class="api-key-row">
        <label>API KEY</label>
        <input type="${apiKeyVisible ? 'text' : 'password'}" id="apiKeyInput"
               placeholder="sk-..."
               value="${escHtml(apiKeys.openai_api_key || '')}"
               onchange="saveApiKey(this.value)"
               onkeydown="if(event.key==='Enter'){this.blur()}">
        <button class="btn-eye" onclick="toggleKeyVisibility()" title="Show/hide key">${apiKeyVisible ? '🙈' : '👁'}</button>
      </div>
      <div class="ai-row">
        <input type="text" id="aiTopic" placeholder="${t('aiTopic')}"
               value="${escHtml(window._aiTopic || '')}"
               oninput="window._aiTopic=this.value">
        <select id="aiMode">
          <option value="openai" ${(window._aiMode||'openai')==='openai'?'selected':''}>OpenAI API</option>
          <option value="boricha" ${window._aiMode==='boricha'?'selected':''}>Boricha (ChatGPT)</option>
        </select>
        <button class="btn btn-ai" onclick="aiGenerate()" ${aiGenerating?'disabled':''}>
          ${btnLabel}
        </button>
      </div>
      <div class="ai-hint">
        ${t('aiHint')} ${t('aiBoricha')}
      </div>
      ${aiError ? `<div class="ai-error">${escHtml(aiError)}</div>` : ''}
    </div>`;
}

async function aiGenerate() {
  const topic = (window._aiTopic || '').trim();
  if (!topic) { aiError = 'Please enter a topic.'; updateUI(); return; }

  const modeEl = document.getElementById('aiMode');
  window._aiMode = modeEl ? modeEl.value : 'openai';

  aiGenerating = true;
  aiError = '';
  updateUI();

  try {
    const bpp = (cfg.branchLayout && cfg.branchLayout.branchesPerParent) || 6;
    const parentNames = ['0','1','2','3','4'].map(i => (cfg.nodeNames||{})[i] || `NODE ${parseInt(i)+2}`);

    const r = await fetch('/api/ai-generate', {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify({
        topic: topic,
        mode: window._aiMode,
        parentNames: parentNames,
        bpp: bpp
      })
    });
    const data = await r.json();

    if (data.error) {
      aiError = data.error;
    } else {
      // Apply generated names
      if (data.groupTitle) { cfg.groupTitle = data.groupTitle; }
      if (data.nodeNames) {
        if (!cfg.nodeNames) cfg.nodeNames = {};
        for (const [k, v] of Object.entries(data.nodeNames)) {
          cfg.nodeNames[k] = v;
        }
      }
      markDirty();
      aiError = '';
      showStatus('AI names generated');
    }
  } catch(e) {
    aiError = 'Request failed: ' + e.message;
  }

  aiGenerating = false;
  updateUI();
}

// --- Node names ---

function nodeNamesHTML() {
  if (!cfg.nodeNames) cfg.nodeNames = {};

  const bpp = (cfg.branchLayout && cfg.branchLayout.branchesPerParent) || 6;

  const baseNodes = [
    ['5', t('center')],
    ['0', '#1'],
    ['1', '#2'],
    ['2', '#3'],
    ['3', '#4'],
    ['4', '#5'],
  ];

  let html = aiPanelHTML();

  // Clear all bar
  html += `
    <div class="clear-all-bar">
      <button class="btn-clear-all" onclick="if(confirm('${t('clearAllConfirm')}')) clearAllNames()">
        ${t('clearAll')}
      </button>
    </div>`;

  for (const [idx, desc] of baseNodes) {
    const val = cfg.nodeNames[idx] || '';
    html += `
      <div class="node-row">
        <div class="node-idx">${idx}</div>
        <div class="node-desc">${desc}</div>
        <div class="node-input">
          <input type="text" value="${escHtml(val)}" placeholder="default"
                 onchange="setNodeName('${idx}', this.value)">
        </div>
        <button class="btn-xs" onclick="clearNodeName('${idx}')">x</button>
      </div>`;
  }

  const parentNames = ['#1', '#2', '#3', '#4', '#5'];
  for (let pi = 0; pi < 5; pi++) {
    const startIdx = 6 + pi * bpp;
    html += `<div class="branch-group">`;
    html += `
      <div class="branch-group-header">
        <div class="branch-group-label">${parentNames[pi]} branches (${bpp})</div>
        <button class="btn-clear-group" onclick="clearGroupNames(${pi}, ${bpp})">${t('clear')}</button>
      </div>`;
    for (let k = 0; k < bpp; k++) {
      const idx = String(startIdx + k);
      const val = cfg.nodeNames[idx] || '';
      const desc = `Branch ${k + 1}`;
      html += `
        <div class="node-row branch">
          <div class="node-idx">${idx}</div>
          <div class="node-desc">${desc}</div>
          <div class="node-input">
            <input type="text" value="${escHtml(val)}" placeholder="default"
                   onchange="setNodeName('${idx}', this.value)">
          </div>
          <button class="btn-xs" onclick="clearNodeName('${idx}')">x</button>
        </div>`;
    }
    html += `</div>`;
  }

  return html;
}

function setNodeName(idx, val) {
  if (!cfg.nodeNames) cfg.nodeNames = {};
  if (val.trim() === '') { delete cfg.nodeNames[idx]; }
  else { cfg.nodeNames[idx] = val; }
  markDirty();
}
function clearNodeName(idx) {
  if (cfg.nodeNames) delete cfg.nodeNames[idx];
  markDirty(); updateUI();
}
function clearAllNames() {
  cfg.nodeNames = {};
  cfg.groupTitle = '';
  markDirty(); updateUI();
}
function clearGroupNames(pi, bpp) {
  if (!cfg.nodeNames) return;
  // clear parent node
  delete cfg.nodeNames[String(pi)];
  // clear its branches
  const start = 6 + pi * bpp;
  for (let k = 0; k < bpp; k++) delete cfg.nodeNames[String(start + k)];
  markDirty(); updateUI();
}

// --- Cluster Management ---

let clusters = [];

async function loadClusters() {
  try {
    const r = await fetch('/api/clusters');
    clusters = await r.json();
  } catch(e) { clusters = []; }
}

async function saveClusters() {
  try {
    await fetch('/api/clusters', {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify(clusters)
    });
    showStatus('Clusters saved');
  } catch(e) { showStatus('Cluster save failed', true); }
}

function clusterManagementHTML() {
  let html = '';
  for (let i = 0; i < clusters.length; i++) {
    const c = clusters[i];
    const cc = c.centerColor || [1,0.2,0.2];
    const hexCol = rgbToHex(cc[0], cc[1], cc[2]);
    html += `
      <div style="border:1px solid var(--border);border-radius:6px;padding:10px 14px;margin-bottom:10px;background:rgba(0,0,0,0.2)">
        <div style="display:flex;align-items:center;gap:10px;margin-bottom:8px">
          <input type="color" value="${hexCol}" style="width:28px;height:28px;border:none;background:none;cursor:pointer"
                 onchange="clusterSetColor(${i},this.value)">
          <span style="font-size:12px;color:var(--tron);font-weight:600;letter-spacing:1px;flex:1">${escHtml(c.id || 'cluster'+i)}</span>
          <button class="btn-xs" style="border-color:var(--red-dim);color:var(--red)" onclick="clusterRemove(${i})">${t('clRemove')}</button>
        </div>
        <div class="row">
          <div class="row-label">${t('clId')}</div>
          <div class="row-control"><input type="text" value="${escHtml(c.id||'')}" onchange="clusters[${i}].id=this.value"></div>
        </div>
        <div class="row">
          <div class="row-label">${t('clTitle')}</div>
          <div class="row-control"><input type="text" value="${escHtml(c.title||'')}" onchange="clusters[${i}].title=this.value"></div>
        </div>
        <div class="row">
          <div class="row-label">${t('clDataFile')}</div>
          <div class="row-control"><input type="text" value="${escHtml(c.dataFile||'')}" onchange="clusters[${i}].dataFile=this.value"></div>
        </div>
        <div class="row">
          <div class="row-label">${t('clAutoOffset')}</div>
          <div class="row-control">
            <div class="toggle ${c.autoOffset?'on':''}"
                 onclick="clusters[${i}].autoOffset=!clusters[${i}].autoOffset;if(clusters[${i}].autoOffset)clusters[${i}].offset='auto';updateUI()"></div>
          </div>
        </div>
        <div class="row">
          <div class="row-label">${t('clLiveReload')}</div>
          <div class="row-control">
            <div class="toggle ${c.liveReload?'on':''}"
                 onclick="clusters[${i}].liveReload=!clusters[${i}].liveReload;updateUI()"></div>
          </div>
        </div>
        <div class="row">
          <div class="row-label">${t('clFetchScript')}</div>
          <div class="row-control"><input type="text" value="${escHtml(c.autoFetchScript||'')}" placeholder="e.g. fetch_news.py" onchange="clusters[${i}].autoFetchScript=this.value"></div>
        </div>
        <div class="row">
          <div class="row-label">${t('clSize')}</div>
          <div class="row-control">
            <input type="range" min="1" max="15" step="0.5" value="${c.polygonRadius||5}"
                   oninput="clusters[${i}].polygonRadius=parseFloat(this.value);this.nextElementSibling.textContent=this.value">
            <span style="font-size:11px;min-width:30px;text-align:right">${c.polygonRadius||5}</span>
          </div>
        </div>
      </div>`;
  }
  html += `
    <div style="display:flex;gap:8px;margin-top:8px">
      <button class="btn" onclick="clusterAdd()">${t('clAdd')}</button>
      <button class="btn btn-primary" onclick="saveClusters()">${t('clSave')}</button>
    </div>`;
  return html;
}

function clusterAdd() {
  clusters.push({
    id: 'cluster' + clusters.length,
    title: 'NEW CLUSTER',
    dataFile: 'data' + clusters.length + '.json',
    centerColor: [0.5, 0.5, 1.0],
    offset: 'auto',
    autoOffset: true,
    liveReload: false,
    autoFetchScript: '',
    polygon: 'auto',
    polygonRadius: 5.0
  });
  updateUI();
}

function clusterRemove(i) {
  if (!confirm('Remove cluster "' + (clusters[i].id||i) + '"?')) return;
  clusters.splice(i, 1);
  updateUI();
}

function clusterSetColor(i, hex) {
  const r = parseInt(hex.slice(1,3),16)/255;
  const g = parseInt(hex.slice(3,5),16)/255;
  const b = parseInt(hex.slice(5,7),16)/255;
  clusters[i].centerColor = [+r.toFixed(2), +g.toFixed(2), +b.toFixed(2)];
  updateUI();
}

function rgbToHex(r, g, b) {
  const toHex = v => Math.round(Math.min(1,Math.max(0,v))*255).toString(16).padStart(2,'0');
  return '#' + toHex(r) + toHex(g) + toHex(b);
}

// --- Section collapse ---

const collapsed = {};
function toggleSection(id) {
  collapsed[id] = !collapsed[id];
  updateUI();
}

function section(id, title, bodyFn) {
  const isCollapsed = collapsed[id];
  return `
    <div class="section">
      <div class="section-header ${isCollapsed ? 'collapsed' : ''}" onclick="toggleSection('${id}')">
        ${title}
        <span class="chevron">\u25BC</span>
      </div>
      <div class="section-body ${isCollapsed ? 'hidden' : ''}">
        ${bodyFn()}
      </div>
    </div>`;
}

// --- Render ---

function updateUI() {
  // Update header with current language
  const ht = document.getElementById('headerTitle');
  if (ht) ht.textContent = t('title');
  const rb = document.getElementById('reloadBtn');
  if (rb) rb.textContent = t('reload');
  const sb = document.getElementById('saveBtn');
  if (sb) sb.innerHTML = t('save') + ' <kbd>Cmd+S</kbd>';

  const app = document.getElementById('app');
  app.innerHTML =
    section('general', t('general'), () =>
      textField('groupTitle', t('groupTitle'), 'NODEGROUP 1')
    ) +
    section('nodes', t('nodes'), nodeNamesHTML) +
    section('highlight', t('highlight'), () =>
      toggle('highlight', 'enabled', t('enabled')) +
      slider('highlight', 'alpha', t('alpha'), 0, 1) +
      slider('highlight', 'endUpOffset', t('endUpOffset'), 0, 0.2) +
      slider('highlight', 'endFwdOffset', t('endFwdOffset'), 0, 0.2) +
      slider('highlight', 'startFwdOffset', t('startFwdOffset'), 0, 0.2)
    ) +
    section('labels', t('labels'), () =>
      slider('labels', 'baseScaleMul', t('baseScaleMul'), 0.1, 3.0) +
      slider('labels', 'branchScaleMul', t('branchScaleMul'), 0.1, 2.0) +
      slider('labels', 'baseScaleMin', t('baseScaleMin'), 0.01, 0.5) +
      slider('labels', 'baseScaleMax', t('baseScaleMax'), 0.05, 1.0) +
      slider('labels', 'branchScaleMin', t('branchScaleMin'), 0.01, 0.5) +
      slider('labels', 'branchScaleMax', t('branchScaleMax'), 0.05, 1.0)
    ) +
    section('branch', t('branch'), () =>
      stepper('branchLayout', 'branchesPerParent', t('branchesPerParent'), 1, 20) +
      slider('branchLayout', 'spreadDeg', t('spreadDeg'), 5, 90, 0.5) +
      slider('branchLayout', 'rMin', t('rMin'), 0.1, 10.0) +
      slider('branchLayout', 'rMax', t('rMax'), 0.5, 20.0)
    ) +
    section('camera', t('camera'), () =>
      slider('camera', 'maxDist', t('maxDist'), 10, 500, 1) +
      slider('camera', 'exitFocusDist', t('exitFocusDist'), 5, 200, 1) +
      slider('camera', 'motherZoom', t('motherZoom'), 5, 200, 1)
    ) +
    section('clusters', t('clusters'), clusterManagementHTML);
}

// --- API ---

async function reload() {
  try {
    const r = await fetch('/api/config');
    cfg = await r.json();
    dirty = false;
    showStatus('Loaded');
    updateUI();
  } catch(e) { showStatus('Load failed', true); }
}

async function save() {
  try {
    await fetch('/api/config', {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify(cfg, null, 2)
    });
    dirty = false;
    showStatus('Saved');
  } catch(e) { showStatus('Save failed', true); }
}

function showStatus(msg, err) {
  const el = document.getElementById('status');
  el.textContent = msg;
  el.className = 'status' + (err ? '' : ' saved');
  setTimeout(() => { el.textContent = dirty ? 'Unsaved changes' : 'Ready'; el.className = 'status'; }, 2000);
}

// Cmd+S
document.addEventListener('keydown', e => {
  if ((e.metaKey || e.ctrlKey) && e.key === 's') { e.preventDefault(); save(); }
});

// Init
window._aiTopic = '';
window._aiMode = 'openai';
(async () => {
  await loadApiKeys();
  await loadPresets();
  await loadClusters();
  await reload();
})();
</script>
</body>
</html>
"""

# ---------------------------------------------------------------------------
# HTTP Server
# ---------------------------------------------------------------------------

class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def do_GET(self):
        if self.path == '/api/config':
            self.send_json(load_config())
        elif self.path == '/api/clusters':
            cfg = load_config()
            self.send_json(cfg.get('clusters', []))
        elif self.path == '/api/apikeys':
            self.send_json(load_apikeys())
        elif self.path == '/api/presets':
            self.send_json(load_presets())
        else:
            self.send_response(200)
            self.send_header('Content-Type', 'text/html; charset=utf-8')
            self.end_headers()
            self.wfile.write(HTML.encode())

    def do_POST(self):
        length = int(self.headers.get('Content-Length', 0))
        body = self.rfile.read(length)

        if self.path == '/api/config':
            try:
                data = json.loads(body)
                save_config(data)
                self.send_json({"ok": True})
            except Exception as e:
                self.send_json({"error": str(e)}, 400)

        elif self.path == '/api/clusters':
            try:
                clusters = json.loads(body)
                if not isinstance(clusters, list):
                    raise ValueError("Expected list of clusters")
                # Auto-generate stub data files for new clusters
                for cl in clusters:
                    df = cl.get("dataFile", "")
                    if df:
                        dfp = Path(__file__).parent / df
                        if not dfp.exists():
                            cc = cl.get("centerColor", [0.5, 0.5, 1.0])
                            stub = _make_stub_data(cl.get("id", "cluster"), cl.get("title", "NEW"), cc)
                            dfp.write_text(json.dumps(stub, indent=2, ensure_ascii=False))
                            print(f"[Clusters] Created stub data: {df}")
                cfg_data = load_config()
                cfg_data['clusters'] = clusters
                save_config(cfg_data)
                self.send_json({"ok": True})
            except Exception as e:
                self.send_json({"error": str(e)}, 400)

        elif self.path == '/api/apikeys':
            try:
                data = json.loads(body)
                save_apikeys(data)
                self.send_json({"ok": True})
            except Exception as e:
                self.send_json({"error": str(e)}, 400)

        elif self.path == '/api/presets':
            try:
                slots = json.loads(body)
                if not isinstance(slots, list):
                    raise ValueError("Expected list")
                # pad/trim to NUM_PRESETS
                slots = (slots + [None] * NUM_PRESETS)[:NUM_PRESETS]
                save_presets(slots)
                self.send_json({"ok": True})
            except Exception as e:
                self.send_json({"error": str(e)}, 400)

        elif self.path == '/api/ai-generate':
            try:
                req = json.loads(body)
                topic = req.get("topic", "")
                mode = req.get("mode", "openai")
                parent_names = req.get("parentNames", [])
                bpp = req.get("bpp", 6)

                if mode == "boricha":
                    result = ai_generate_boricha(topic, parent_names, bpp)
                else:
                    result = ai_generate_openai(topic, parent_names, bpp)

                self.send_json(result)
            except Exception as e:
                self.send_json({"error": str(e)}, 500)
        else:
            self.send_json({"error": "not found"}, 404)

    def send_json(self, obj, code=200):
        self.send_response(code)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Access-Control-Allow-Origin', '*')
        self.end_headers()
        self.wfile.write(json.dumps(obj, indent=2, ensure_ascii=False).encode())


def load_config():
    if CONFIG_PATH.exists():
        return json.loads(CONFIG_PATH.read_text())
    return {
        "version": 1,
        "groupTitle": "NODEGROUP 1",
        "nodeNames": {},
        "highlight": {"enabled": True, "alpha": 0.28, "endUpOffset": 0.03, "endFwdOffset": 0.01, "startFwdOffset": 0.02},
        "labels": {"baseScaleMin": 0.09, "baseScaleMax": 0.22, "baseScaleMul": 1.0, "branchScaleMul": 0.62, "branchScaleMin": 0.055, "branchScaleMax": 0.14},
        "branchLayout": {"branchesPerParent": 6, "spreadDeg": 26.0, "rMin": 1.40, "rMax": 3.80},
        "camera": {"maxDist": 120.0, "exitFocusDist": 60.0, "motherZoom": 45.0}
    }


def save_config(data):
    tmp = CONFIG_PATH.with_suffix('.tmp')
    tmp.write_text(json.dumps(data, indent=2, ensure_ascii=False))
    tmp.replace(CONFIG_PATH)


if __name__ == '__main__':
    keys = load_apikeys()
    has_key = bool(keys.get("openai_api_key")) or bool(os.environ.get("OPENAI_API_KEY"))
    print(f"OpenAI API Key: {'configured' if has_key else 'NOT SET (enter in Web UI)'}")
    print(f"4Boricha dir:   {'found' if BORICHA_DIR.exists() else 'NOT FOUND'}")
    server = HTTPServer(('127.0.0.1', PORT), Handler)
    url = f'http://localhost:{PORT}'
    print(f'\nPikaso Settings running at {url}')
    print('Press Ctrl+C to stop.\n')
    webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print('\nStopped.')
        server.server_close()
