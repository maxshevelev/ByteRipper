# Records the voice-over of a film on a machine with an NVIDIA GPU. Russian: ESpeech-TTS-1 RL-V2 (an F5-TTS model,
# stress marks from RUAccent) in the voice of a short reference recording. English: Chatterbox (MIT), slow and calm,
# in the timbre of REF: ref-echo.wav, made by voice-ref-echo.py from Kokoro's am_echo, the plain voice of a man at the
# bench that the user chose (2026-12-25); "-" for Chatterbox's own voice. ENGINE=kokoro: Kokoro (Apache 2.0) itself, in
# KOKORO_VOICE (am_echo); Whisper heard more slips in it, so it is not the default. Whisper large-v3 hears each take back, and a take that drops
# or invents words, or loses the last one, is made again, up to 4 times more, keeping the closest. A line's `fix` is a list
# of [regex, replacement] applied to the Russian stressed text (RUAccent reads «все» as «всё» where it is the plural).
# A Russian line's `speed` sets its pace (0.8 when absent): less is slower, for a line that comes out hurried.
# TAKES good takes of a line are made (6) and the cleanest is kept: fewest clicks, least noise; dress() then makes it ready. No breath
# before a line: the user found a synthetic one unnatural in both languages (2026-12-25).
#   python voice.py narration-FILM.json LANG REF.wav|- "REF TEXT" OUT/
# writes OUT/SCENE-LINE.wav (end-LINE for the closing card), OUT/cues.json (the length of each, in seconds) and
# OUT/heard.txt (what Whisper heard, for a person to read). Needs soundfile, faster-whisper, torch, and f5-tts with
# ruaccent for Russian, kokoro (with spaCy's en_core_web_sm) or chatterbox-tts for English: each in its own
# environment, named by PYTHON for voice-gpus.sh.
# SHARD=k/n records only every n-th line from the k-th, into cues-k.json and heard-k.txt, so that n processes, one per GPU
# (CUDA_VISIBLE_DEVICES), share a film; voice-gpus.sh runs them and joins their lists. ONLY=REGEX records only the lines
# whose keys match (ONLY='2-.*' for scene 2); voice-gpus.sh then updates the cues.json already in OUT.
import sys, os, re, json, difflib, numpy as np, soundfile as sf, torch
from faster_whisper import WhisperModel

narration, lang, ref, ref_text, out = sys.argv[1:6]
os.makedirs(out, exist_ok=True)
N = json.load(open(narration))[lang]
lines = [(f"{i}-{j}", l) for i, s in enumerate(N["scenes"]) for j, l in enumerate(s or [])] + [(f"end-{j}", l) for j, l in enumerate(N.get("end", []))]
if os.environ.get("ONLY"): lines = [x for x in lines if re.fullmatch(os.environ["ONLY"], x[0])]
k, n = map(int, os.environ.get("SHARD", "0/1").split("/")); lines = lines[k::n]; tag = f"-{k}" if n > 1 else ""
if lang == "ru":
    from huggingface_hub import hf_hub_download
    from ruaccent import RUAccent
    from f5_tts.infer.utils_infer import infer_process, load_model, load_vocoder, preprocess_ref_audio_text
    from f5_tts.model import DiT
    acc = RUAccent(); acc.load(omograph_model_size="turbo3.1", use_dictionary=True, tiny_mode=False)
    repo = "ESpeech/ESpeech-TTS-1_RL-V2"
    model = load_model(DiT, dict(dim=1024, depth=22, heads=16, ff_mult=2, text_dim=512, conv_layers=4), hf_hub_download(repo, "espeech_tts_rlv2.pt"), vocab_file=hf_hub_download(repo, "vocab.txt"))
    vocoder = load_vocoder()
    ra, rt = preprocess_ref_audio_text(ref, acc.process_all(ref_text))
    def stressed(l):
        text = acc.process_all(l["say"])
        for a, b in l.get("fix", []): text = re.sub(a, b, text)
        return text
    say = lambda text: infer_process(ra, rt, text, model, vocoder, cross_fade_duration=0.15, nfe_step=48, speed=l.get("speed", 0.8))[:2]
elif os.environ.get("ENGINE") == "kokoro":
    from kokoro import KPipeline
    pipe, voice = KPipeline(lang_code="a", device="cuda"), os.environ.get("KOKORO_VOICE", "am_echo")
    stressed = lambda l: l["say"]
    say = lambda text: (np.concatenate([a.numpy() for _, _, a in pipe(text, voice=voice, speed=0.9)]), 24000)
else:
    from chatterbox.tts import ChatterboxTTS
    model = ChatterboxTTS.from_pretrained(device="cuda")
    stressed = lambda l: l["say"]
    # A low cfg_weight makes the delivery slower and more even; a mild exaggeration keeps it calm.
    say = lambda text: (model.generate(text, **({"audio_prompt_path": ref} if ref != "-" else {}), exaggeration=0.4, cfg_weight=0.3).squeeze(0).cpu().numpy(), model.sr)
asr = WhisperModel("large-v3", device="cuda", compute_type="float16")
norm = lambda s: re.sub(r"[^\w]+", "", s.lower().replace("ё", "е"))
def loud(w, sr):
    # The level of every 5 ms, and the level of speech in the take.
    n = int(.005 * sr); e = np.sqrt(np.convolve(w ** 2, np.ones(2 * n) / (2 * n), "same")[::n] + 1e-12)
    return n, e, np.percentile(e, 90)
def spread(x, k, how):
    return how(np.lib.stride_tricks.sliding_window_view(np.pad(x, k, mode="edge"), 2 * k + 1), axis=1)
def dress(w, sr):
    # Makes a take ready to be laid beside others: no rumble, the hiss between the words pushed down, one level, no peak near full
    # scale, a soft start and a soft end. A take cut short in its own noise is heard as a seam (user, 2027-01-01).
    X = np.fft.rfft(w.astype(np.float64)); f = np.fft.rfftfreq(len(w), 1 / sr); w = np.fft.irfft(X * np.clip((f - 45) / 30, 0, 1), len(w))
    n, e, top = loud(w, sr); w = w * (.1 / top); e = e * (.1 / top)
    on = np.flatnonzero(e > .1 * 10 ** (-32 / 20)); a, b = max(0, on[0] * n - int(.05 * sr)), min(len(w), on[-1] * n + int(.18 * sr))
    near = spread(e, 9, np.max); g = np.clip(near / (.1 * 10 ** (-27 / 20)), 10 ** (-24 / 20), 1) ** 1.3; g = spread(g, 6, np.mean)
    w = w * np.interp(np.arange(len(w)), np.arange(len(g)) * n, g); k = int(.003 * sr); m = np.lib.stride_tricks.sliding_window_view(np.pad(np.abs(w), k), 2 * k + 1).max(1)
    h = np.hanning(2 * k + 1); w = w * np.convolve(np.pad(np.minimum(1, .45 / np.maximum(m, 1e-6)), k, mode="edge"), h / h.sum(), "valid"); w = w[a:b]
    i, o = int(.04 * sr), int(.12 * sr); w[:i] *= np.sin(np.linspace(0, np.pi / 2, i)) ** 2; w[-o:] *= np.cos(np.linspace(0, np.pi / 2, o)) ** 2
    return np.concatenate([np.zeros(int(.1 * sr)), w, np.zeros(int(.25 * sr))]).astype(np.float32)
def dirt(w, sr):
    # How unclean a take is: clicks (sharp bursts above 5 kHz), noise under its pauses, peaks far above the speech.
    X = np.fft.rfft(w); f = np.fft.rfftfreq(len(w), 1 / sr); h = np.abs(np.fft.irfft(X * (f > 5000), len(w))); k = int(.005 * sr)
    m = np.sqrt(np.convolve(h ** 2, np.ones(4 * k) / (4 * k), "same")) + 1e-4; c = np.flatnonzero((h > 7 * m) & (h > .01)); clicks = 1 + int((np.diff(c) > k).sum()) if len(c) else 0
    _, e, top = loud(w, sr); q = e[e < np.percentile(e, 25)]; on = np.flatnonzero(e > top * 10 ** (-32 / 20))
    return clicks + max(0, 20 * np.log10(np.median(q) / top) + 45) / 6 + max(0, 20 * np.log10(np.abs(w).max() / top) - 14) / 3
def tail(say, heard):
    # How well the end of what was heard matches the end of the line: a dropped or cut last word scores low.
    a, b = norm(say)[-8:], norm(heard)[-12:]
    return difflib.SequenceMatcher(None, a, b).find_longest_match(0, len(a), 0, len(b)).size / max(1, len(a))
TAKES = int(os.environ.get("TAKES", 6))
cues, heard = {}, []
for key, l in lines:
    text = stressed(l); best = None; done = 0
    for take in range(TAKES + 4):
        torch.manual_seed(7919 * len(cues) + take)
        w, sr = say(text)
        sf.write(os.path.join(out, f"take{tag}.wav"), w, sr)
        h = " ".join(s.text.strip() for s in asr.transcribe(os.path.join(out, f"take{tag}.wav"), language=lang)[0])
        score = 0.7 * difflib.SequenceMatcher(None, norm(l["say"]), norm(h)).ratio() + 0.3 * tail(l["say"], h)
        # Of the takes that say the line (within 0.03 of the best heard) the cleanest is kept.
        d = dirt(np.asarray(w, dtype=np.float64), sr); take_ = (score, w, h, take, d)
        if not best or score > best[0] + .03 or (score >= best[0] - .03 and d < best[4]): best = (max(score, best[0] if best and score >= best[0] - .03 else 0), *take_[1:])
        done += score >= 0.9
        if done >= TAKES: break
    w = dress(best[1], sr)
    sf.write(os.path.join(out, f"{key}.wav"), w, sr)
    cues[key] = round(len(w) / sr, 3)
    heard.append(f"{key}\t{best[0]:.2f}\ttake {best[3]}, dirt {best[4]:.1f}\t{cues[key]:.2f}s\t{best[2]}\n\t\t\t\t{text}")
    print(heard[-1], flush=True)
os.remove(os.path.join(out, f"take{tag}.wav"))
json.dump(cues, open(os.path.join(out, f"cues{tag}.json"), "w"), indent=1)
open(os.path.join(out, f"heard{tag}.txt"), "w").write("\n".join(heard) + "\n")
