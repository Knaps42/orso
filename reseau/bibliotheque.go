package main

// Bibliothèque C du réseau privé, liée directement dans l'app Orso (go build -buildmode=c-archive) :
// plus de programme « orso-reseau » séparé dans le Moniteur d'activité.

/*
#include <stdint.h>
*/
import "C"

import "sync"

var lancement sync.Once

// OrsoReseauDemarrer démarre le réseau privé en arrière-plan (une seule fois par processus).
// Renvoie 0 si le démarrage est lancé, 1 s'il l'était déjà.
//
//export OrsoReseauDemarrer
func OrsoReseauDemarrer(dossier, etatFichier *C.char, port C.int, nom *C.char) C.int {
	deja := C.int(1)
	d, e, n, p := C.GoString(dossier), C.GoString(etatFichier), C.GoString(nom), int(port)
	lancement.Do(func() {
		deja = 0
		go func() {
			if err := lancer(d, e, p, n); err != nil {
				ecrire(func(x *etat) { x.Etat, x.Souci = "Erreur", "réseau privé : "+err.Error() })
			}
		}()
	})
	return deja
}

// OrsoReseauArreter ferme proprement le réseau privé (à l'arrêt de l'app).
//
//export OrsoReseauArreter
func OrsoReseauArreter() {
	if s := serveurActuel.Load(); s != nil {
		s.Close()
	}
}
