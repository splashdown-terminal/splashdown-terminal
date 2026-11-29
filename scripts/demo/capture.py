#!/usr/bin/env python3
"""Captures marketing screenshots and video frames from the staged demo (run scripts/demo/stage.sh first).
Usage: capture.py <out-dir>   → PNGs in <out-dir>, frames in <out-dir>/frames"""
import json, os, subprocess, sys, threading, time
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from bfauto import call

SOCK = "/private/tmp/splashdown-demo/auto.sock"
OUT = sys.argv[1]
FRAMES = os.path.join(OUT, "frames")
os.makedirs(FRAMES, exist_ok=True)

def do(**request): return call(SOCK, request)
def state(): return do(cmd="state")
def key(k, *mods): do(cmd="key", key=k, mods=list(mods))
def typed(text, pause=0.045):
    for ch in text:
        do(cmd="type", text=ch); time.sleep(pause)
def wait(seconds): time.sleep(seconds)

def shot(name, settings=False):
    number = state()["settingsWindow" if settings else "windowNumber"]
    path = os.path.join(OUT, name + ".png")
    subprocess.run(["screencapture", "-x", "-o", "-l", str(number), path], check=True)
    subprocess.run(["sips", "-Z", "2400", path], stdout=subprocess.DEVNULL)
    print("saved", path)

recording = False
def record():
    index = 0
    while recording:
        started = time.time()
        subprocess.run(["screencapture", "-x", "-o", "-l", str(window), os.path.join(FRAMES, f"f{index:05d}.png")])
        index += 1
        time.sleep(max(0, 0.1 - (time.time() - started)))

do(cmd="resize", width=1600, height=980)
wait(0.5)
window = state()["windowNumber"]
do(cmd="layout", tree=["h", "Claude · checkout-api", ["v", "checkout-api", "api shell", 0.52], 0.5], focus="api shell")
wait(1.2)
do(cmd="seed", aliases=[["k", "kubectl"], ["gs", "git status"], ["dc", "docker compose"], ["tf", "terraform"], ["gco", "git checkout"]],
   env=[["EDITOR", "nvim"], ["KUBECONFIG", "~/.kube/dev.yaml", "Main"], ["DOCKER_CONTEXT", "orbstack"], ["API_TOKEN", "sk-live-4f9a2c71"], ["STAGE", "dev"]],
   todos=["Review the payments refund PR", "Bump node to 22 in web", "Ask infra about the kafka quota"])
typed("git status --short && git log --oneline | head -3"); key("return"); wait(0.8)

# --- stills
shot("01-workspace")
key("a", "cmd", "shift"); wait(0.8)
shot("02-action-list")
key("a", "cmd", "shift"); wait(0.3)
do(cmd="search", category="all"); wait(0.5); typed("pay"); wait(0.8)
shot("03-search")
key("escape"); wait(0.3)
key("o", "cmd", "shift"); wait(2.2)
shot("04-overview")
key("o", "cmd", "shift"); wait(0.3)
key("t", "cmd", "shift"); wait(0.7)
shot("05-todos")
key("t", "cmd", "shift"); wait(0.3)
do(cmd="settings", tab="environment"); wait(1.0)
shot("06-environment", settings=True)
do(cmd="settings", tab="aliases"); wait(0.8)
shot("07-aliases", settings=True)
do(cmd="settings", tab="appearance"); wait(0.8)
shot("08-themes", settings=True)
do(cmd="closeSettings"); wait(0.4)

# --- a second context, for the context switcher
key("n", "cmd", "shift"); wait(0.6); typed("Hotfix · login crash"); key("return"); wait(0.8)
key("t", "cmd"); wait(1.2); typed("cd ~/work/web && git switch -c hotfix/login-crash"); key("return"); wait(0.8)
do(cmd="press", id="context.switcher"); wait(0.6)
shot("09-realms")  # file name kept: README and site link to it
key("escape"); wait(0.3)
key("1", "ctrl"); wait(0.8)
do(cmd="run", id="theme.Splashdown Light"); wait(1.0)
shot("10-light")
do(cmd="run", id="theme.Splashdown Dark"); wait(0.8)

# --- video: one continuous take of the main flows
recording = True
thread = threading.Thread(target=record); thread.start()
wait(1.2)
key("a", "cmd", "shift"); wait(1.6)                      # everything that needs me
do(cmd="press", id="option.Claude · checkout-api.1"); wait(2.4)   # allow from the list
do(cmd="press", id="option.Codex · payments.1"); wait(2.2)
key("a", "cmd", "shift"); wait(0.8)
do(cmd="doubleShift"); wait(0.8); typed("kafka", 0.09); wait(1.0); key("return"); wait(1.4)   # search everything
key("o", "cmd", "shift"); wait(2.4); key("o", "cmd", "shift"); wait(0.6)                      # overview
key("2", "ctrl"); wait(1.6)                              # switch context in a keystroke
key("1", "ctrl"); wait(1.4)
key("t", "cmd", "shift"); wait(1.6); key("t", "cmd", "shift"); wait(0.8)
recording = False
thread.join()
print("frames", len(os.listdir(FRAMES)))
