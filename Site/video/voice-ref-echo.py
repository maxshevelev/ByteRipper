# A reference for Chatterbox: about 10 s of Kokoro am_echo, calm, plain sentences.
import numpy as np, soundfile as sf
from kokoro import KPipeline
p = KPipeline(lang_code="a")
t = "I open the dump, look at the regions one by one, and check what the board actually has. Nothing fancy, just the usual bench work."
a = np.concatenate([x.numpy() for _, _, x in p(t, voice="am_echo", speed=0.95)])
sf.write("ref-echo.wav", a, 24000); print(round(len(a) / 24000, 2), "s")
