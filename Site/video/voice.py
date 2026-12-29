# Records the voice-over of a film on a machine with an NVIDIA GPU. Russian: ESpeech-TTS-1 RL-V2 (an F5-TTS model,
# stress marks from RUAccent) in the voice of a short reference recording. English: Chatterbox (MIT), slow and calm,
# in the timbre of REF: ref-echo.wav, made by voice-ref-echo.py from Kokoro's am_echo, the plain voice of a man at the
# bench that the user chose (2026-12-25); "-" for Chatterbox's own voice. ENGINE=kokoro: Kokoro (Apache 2.0) itself, in
# KOKORO_VOICE (am_echo); Whisper heard more slips in it, so it is not the default. Whisper large-v3 hears each take back, and a take that drops
# or invents words, or loses the last one, is made again, up to 5 times, keeping the closest. A line's `fix` is a list
# of [regex, replacement] applied to the Russian stressed text (RUAccent reads «все» as «всё» where it is the plural).
# A Russian line's `speed` sets its pace (0.8 when absent): less is slower, for a line that comes out hurried.
# Each kept take is trimmed, fades in over 25 ms after 0.12 s of silence and ends with a margin of silence. No breath
# before it: the user found a synthetic one unnatural in both languages (2026-12-25).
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
rng = np.random.default_rng(3)
def breath(sr, n=0.42):
    # An intake of breath: noise in the band of breathing, swelling and fading, quiet beside the voice.
    k = int(n * sr); X = np.fft.rfft(rng.standard_normal(k)); f = np.fft.rfftfreq(k, 1 / sr)
    x = np.fft.irfft(X * np.clip((f - 150) / 250, 0, 1) * np.clip((3800 - f) / 1800, 0, 1) / (1 + f / 1200), k)
    x *= np.sin(np.pi * np.linspace(0, 1, k)) ** 2 * np.linspace(.5, 1, k)
    return x / np.abs(x).max()
def dress(w, sr, breathe):
    # Trims the take to the voice, fades it in over 25 ms, puts a breath 0.12 s before it and 0.3 s of silence after it.
    a = np.abs(w); on = np.flatnonzero(a > 0.02 * a.max()); w = w[max(0, on[0] - int(.02 * sr)): on[-1] + int(.12 * sr)].astype(np.float32)
    w[:int(.025 * sr)] *= np.linspace(0, 1, int(.025 * sr))
    return np.concatenate([breath(sr) * 0.045 * a.max() if breathe else np.zeros(0), np.zeros(int(.12 * sr)), w, np.zeros(int(.3 * sr))]).astype(np.float32)
def tail(say, heard):
    # How well the end of what was heard matches the end of the line: a dropped or cut last word scores low.
    a, b = norm(say)[-8:], norm(heard)[-12:]
    return difflib.SequenceMatcher(None, a, b).find_longest_match(0, len(a), 0, len(b)).size / max(1, len(a))
cues, heard = {}, []
for key, l in lines:
    text = stressed(l); best = None
    for take in range(5):
        torch.manual_seed(7919 * len(cues) + take)
        w, sr = say(text)
        sf.write(os.path.join(out, f"take{tag}.wav"), w, sr)
        h = " ".join(s.text.strip() for s in asr.transcribe(os.path.join(out, f"take{tag}.wav"), language=lang)[0])
        score = 0.7 * difflib.SequenceMatcher(None, norm(l["say"]), norm(h)).ratio() + 0.3 * tail(l["say"], h)
        if not best or score > best[0]: best = (score, w, h, take)
        if score >= 0.9: break
    w = dress(best[1], sr, False)
    sf.write(os.path.join(out, f"{key}.wav"), w, sr)
    cues[key] = round(len(w) / sr, 3)
    heard.append(f"{key}\t{best[0]:.2f}\ttake {best[3]}\t{cues[key]:.2f}s\t{best[2]}\n\t\t\t\t{text}")
    print(heard[-1], flush=True)
os.remove(os.path.join(out, f"take{tag}.wav"))
json.dump(cues, open(os.path.join(out, f"cues{tag}.json"), "w"), indent=1)
open(os.path.join(out, f"heard{tag}.txt"), "w").write("\n".join(heard) + "\n")
