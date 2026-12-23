# Sons de test (voix de synthèse Piper, jamais de vraie voix) : « toi » = fr_FR-tom, « la télé » = fr_FR-siwis.
# Usage : python3 fabriquer.py <dossier de sortie>   (modèles Piper dans $ORSO_PIPER, défaut /home/claude/modeles)
import wave, sys, os, subprocess, tempfile
from piper import PiperVoice
M=os.environ.get("ORSO_PIPER","/home/claude/modeles")
voix={"moi":f"{M}/vits-piper-fr_FR-tom-medium/fr_FR-tom-medium.onnx","tele":f"{M}/vits-piper-fr_FR-siwis-medium/fr_FR-siwis-medium.onnx"}
phrases={
 "moi_nom":("moi","Orso, ouvre Safari s'il te plaît."),
 "moi_2":("moi","Lance la musique du matin."),
 "moi_3":("moi","Quelle heure est-il à Bangkok ?"),
 "moi_4":("moi","Cherche la météo de demain."),
 "moi_5":("moi","Tu peux ouvrir mes mails ?"),
 "moi_pasmoi":("moi","Non, c'est pas moi."),
 "moi_court1":("moi","Bonjour, c'est moi."),
 "moi_court2":("moi","Quelle heure est-il ?"),
 "moi_court3":("moi","Ouvre mes mails."),
 "moi_ours":("moi","Ours, ouvre Safari."),
 "moi_orsaute":("moi","Or saute, mets de la musique."),
 "moi_seul":("moi","Orso ?"),
 "moi_orsa":("moi","Orsa, quelle heure est-il ?"),
 "tele_1":("tele","Tu peux ouvrir mes mails ?"),
 "tele_2":("tele","Hier, il a plu sur Paris toute la journée."),
 "tele_3":("tele","Les marchés ont fortement reculé ce matin."),
}
out=sys.argv[1]
cache={}
for nom,(v,t) in phrases.items():
    if v not in cache: cache[v]=PiperVoice.load(voix[v])
    tmp=os.path.join(tempfile.gettempdir(),f"{nom}_22.wav")
    with wave.open(tmp,"wb") as f: cache[v].synthesize_wav(t,f)
    subprocess.run(["ffmpeg","-loglevel","error","-y","-i",tmp,"-ar","16000","-ac","1","-sample_fmt","s16","-map_metadata","-1","-fflags","+bitexact","-flags:a","+bitexact",f"{out}/{nom}.wav"],check=True)
