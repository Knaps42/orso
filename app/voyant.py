"""Voyant à l'écran du Mac : une pastille en haut de l'écran, un liseré lumineux quand Orso agit,
et une bulle pour ses réponses. Processus à part, piloté par des lignes JSON sur l'entrée standard.

{"etat": "repos|ecoute|reflechit|agit|accord", "texte": "…"}   état et petite phrase de la pastille
{"bulle": "…", "qui": "claude|systeme|toi"}                      réponse affichée quelques secondes
Il ne prend jamais la souris ni le clavier, et il est exclu des captures d'écran.
"""
import os, time, json, sys, threading

import objc
from AppKit import (NSApplication, NSApplicationActivationPolicyAccessory, NSBackingStoreBuffered, NSColor, NSFont,
                    NSMakeRect, NSPanel, NSScreen, NSTextField, NSView, NSWindowCollectionBehaviorCanJoinAllSpaces,
                    NSWindowCollectionBehaviorFullScreenAuxiliary, NSWindowCollectionBehaviorStationary,
                    NSWindowStyleMaskBorderless, NSWindowStyleMaskNonactivatingPanel, NSLineBreakByWordWrapping,
                    NSTextAlignmentLeft)
from PyObjCTools import AppHelper
from Quartz import CABasicAnimation, CGColorCreateGenericRGB

COULEURS = {"repos": (.35, .55, 1, 1), "ecoute": (.13, .76, .9, 1), "reflechit": (.64, .42, 1, 1),
            "agit": (1, .54, .24, 1), "accord": (.94, .71, .16, 1)}
MOTS = {"repos": "Orso est là", "ecoute": "J'écoute…", "reflechit": "Je m'en occupe…", "agit": "J'y vais…",
        "accord": "J'attends ton feu vert"}
NIVEAU = 25              # au-dessus des fenêtres et des menus (niveau de la barre d'état)
SANS_PARTAGE = 0         # NSWindowSharingNone : absent des captures d'écran


def couleur(c, a=None):
    return CGColorCreateGenericRGB(c[0], c[1], c[2], c[3] if a is None else a)


def panneau(cadre):
    p = NSPanel.alloc().initWithContentRect_styleMask_backing_defer_(
        cadre, NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel, NSBackingStoreBuffered, False)
    p.setOpaque_(False)
    p.setBackgroundColor_(NSColor.clearColor())
    p.setHasShadow_(False)
    p.setIgnoresMouseEvents_(True)
    p.setLevel_(NIVEAU)
    p.setSharingType_(SANS_PARTAGE)
    p.setHidesOnDeactivate_(False)
    p.setCollectionBehavior_(NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary
                             | NSWindowCollectionBehaviorFullScreenAuxiliary)
    v = NSView.alloc().initWithFrame_(NSMakeRect(0, 0, cadre.size.width, cadre.size.height))
    v.setWantsLayer_(True)
    p.setContentView_(v)
    return p, v


def etiquette(cadre, taille, gras=False, lignes=1):
    t = NSTextField.alloc().initWithFrame_(cadre)
    t.setBezeled_(False)
    t.setDrawsBackground_(False)
    t.setEditable_(False)
    t.setSelectable_(False)
    t.setTextColor_(NSColor.whiteColor())
    t.setFont_(NSFont.boldSystemFontOfSize_(taille) if gras else NSFont.systemFontOfSize_(taille))
    t.setAlignment_(NSTextAlignmentLeft)
    t.setMaximumNumberOfLines_(lignes)
    t.cell().setLineBreakMode_(NSLineBreakByWordWrapping)
    t.cell().setWraps_(lignes > 1)
    return t


class Voyant:
    def __init__(self):
        principal = NSScreen.screens()[0]          # l'écran avec la barre des menus
        ecran = principal.frame()
        self.ecran = ecran
        haut = principal.visibleFrame()
        self.y0 = haut.origin.y + haut.size.height - 12          # juste sous la barre des menus
        # liseré autour de l'écran
        self.bord, vb = panneau(ecran)
        c = vb.layer()
        c.setBorderWidth_(5)
        c.setCornerRadius_(10)
        c.setShadowRadius_(18)
        c.setShadowOpacity_(1)
        c.setShadowOffset_((0, 0))
        self.calque_bord = c
        # pastille
        self.pastille, vp = panneau(NSMakeRect(0, 0, 300, 38))
        l = vp.layer()
        l.setBackgroundColor_(couleur((.08, .09, .12, .88)))
        l.setCornerRadius_(19)
        l.setBorderWidth_(1)
        self.calque_pastille = l
        point = NSView.alloc().initWithFrame_(NSMakeRect(14, 13, 12, 12))
        point.setWantsLayer_(True)
        point.layer().setCornerRadius_(6)
        vp.addSubview_(point)
        self.point = point.layer()
        self.mot = etiquette(NSMakeRect(34, 9, 254, 20), 13, gras=True)
        vp.addSubview_(self.mot)
        # bulle de réponse
        self.bulle, vbu = panneau(NSMakeRect(0, 0, 400, 80))
        lb = vbu.layer()
        lb.setBackgroundColor_(couleur((.08, .09, .12, .92)))
        lb.setCornerRadius_(14)
        self.vbulle = vbu
        self.texte = etiquette(NSMakeRect(18, 12, 504, 56), 14, lignes=6)
        vbu.addSubview_(self.texte)
        self.etat, self.cacher_pastille, self.cacher_bulle, self.n_bulle = "repos", None, None, 0
        self.appliquer("repos", "Orso est là")

    def placer(self, fenetre, largeur, hauteur, y):
        x = self.ecran.origin.x + (self.ecran.size.width - largeur) / 2
        fenetre.setFrame_display_(NSMakeRect(x, y - hauteur, largeur, hauteur), True)

    def appliquer(self, etat, texte=None):
        self.etat = etat if etat in COULEURS else "repos"
        c = COULEURS[self.etat]
        mot = (texte or MOTS[self.etat]).replace("\n", " ")
        mot = mot if len(mot) <= 60 else mot[:58] + "…"
        self.mot.setStringValue_(mot)
        largeur = min(520, max(170, 52 + self.mot.attributedStringValue().size().width))
        self.mot.setFrame_(NSMakeRect(34, 9, largeur - 44, 20))
        self.placer(self.pastille, largeur, 38, self.y0)
        self.pastille.contentView().setFrame_(NSMakeRect(0, 0, largeur, 38))
        self.point.setBackgroundColor_(couleur(c))
        self.calque_pastille.setBorderColor_(couleur(c, .7))
        self.pastille.orderFrontRegardless()
        anim = CABasicAnimation.animationWithKeyPath_("opacity")
        anim.setFromValue_(1)
        anim.setToValue_(.35)
        anim.setDuration_(.8 if self.etat in ("ecoute", "agit") else 1.4)
        anim.setAutoreverses_(True)
        anim.setRepeatCount_(1e9)
        self.point.removeAllAnimations()
        if self.etat != "repos":
            self.point.addAnimation_forKey_(anim, "pouls")
        # le liseré : seulement quand Orso a la main sur le Mac
        if self.etat in ("agit", "reflechit", "accord"):
            self.calque_bord.setBorderColor_(couleur(c, .9))
            self.calque_bord.setShadowColor_(couleur(c))
            self.bord.orderFrontRegardless()
            lueur = CABasicAnimation.animationWithKeyPath_("opacity")
            lueur.setFromValue_(1)
            lueur.setToValue_(.45)
            lueur.setDuration_(1.2)
            lueur.setAutoreverses_(True)
            lueur.setRepeatCount_(1e9)
            self.calque_bord.removeAllAnimations()
            self.calque_bord.addAnimation_forKey_(lueur, "lueur")
        else:
            self.bord.orderOut_(None)
        # au repos, la pastille s'efface au bout de quelques secondes
        if self.cacher_pastille:
            self.cacher_pastille.cancel()
            self.cacher_pastille = None
        if self.etat == "repos":
            self.cacher_pastille = threading.Timer(4, lambda: AppHelper.callAfter(self.effacer_pastille))
            self.cacher_pastille.start()

    def effacer_pastille(self):
        if self.etat == "repos":
            self.pastille.orderOut_(None)

    def montrer_bulle(self, texte, qui):
        texte = " ".join(texte.split())[:600]
        if not texte:
            return
        self.texte.setStringValue_(texte)
        self.texte.setTextColor_(NSColor.colorWithCalibratedRed_green_blue_alpha_(1, .85, .5, 1) if qui == "systeme"
                                 else NSColor.whiteColor())
        lignes = min(6, max(1, len(texte) // 62 + 1))
        hauteur = 24 + lignes * 19
        self.texte.setFrame_(NSMakeRect(18, 12, 504, hauteur - 24))
        self.vbulle.setFrame_(NSMakeRect(0, 0, 400, hauteur))
        self.placer(self.bulle, 400, hauteur, self.y0 - 46)
        self.bulle.orderFrontRegardless()
        if self.cacher_bulle:
            self.cacher_bulle.cancel()
        self.n_bulle += 1
        n = self.n_bulle
        self.cacher_bulle = threading.Timer(min(20, 5 + len(texte) / 18), lambda: AppHelper.callAfter(self.effacer_bulle, n))
        self.cacher_bulle.start()

    def effacer_bulle(self, n):
        if n == self.n_bulle:       # une bulle plus récente reste affichée
            self.bulle.orderOut_(None)

    def recevoir(self, ligne):
        try:
            m = json.loads(ligne)
        except ValueError:
            return
        if not isinstance(m, dict):
            return
        if "etat" in m:
            self.appliquer(m["etat"], m.get("texte"))
        if m.get("bulle"):
            self.montrer_bulle(m["bulle"], m.get("qui", "claude"))


def lire(v):
    for ligne in sys.stdin:
        AppHelper.callAfter(v.recevoir, ligne)
    AppHelper.callAfter(AppHelper.stopEventLoop)        # Orso fermé : le voyant disparaît
    time.sleep(1)
    os._exit(0)                                         # et le processus avec, quoi qu'il arrive


def main():
    app = NSApplication.sharedApplication()
    app.setActivationPolicy_(NSApplicationActivationPolicyAccessory)     # ni icône dans le Dock, ni menu
    v = Voyant()
    threading.Thread(target=lire, args=(v,), daemon=True).start()
    AppHelper.runEventLoop(installInterrupt=True)


if __name__ == "__main__":
    with objc.autorelease_pool():
        main()
