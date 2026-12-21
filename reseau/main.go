// pilote-reseau : fait de Pilote un appareil de ton réseau privé Tailscale, sans app Tailscale ni droits
// administrateur sur le Mac, et le sert en HTTPS (adresse en .ts.net) à tes seuls appareils.
//
// Il écrit son état dans un petit fichier JSON que Pilote lit : lien de connexion, adresse, souci éventuel.
package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

type etat struct {
	Etat    string `json:"etat"`              // NeedsLogin, Starting, Running…
	Lien    string `json:"lien,omitempty"`    // lien de connexion à ouvrir (depuis n'importe quel appareil)
	Nom     string `json:"nom,omitempty"`     // adresse sur le réseau privé, sans le point final
	HTTPS   bool   `json:"https"`             // Pilote est servi en HTTPS
	Souci   string `json:"souci,omitempty"`   // ce qui bloque, en clair
	Reglage string `json:"reglage,omitempty"` // page à ouvrir pour le régler
	Heure   string `json:"heure"`
}

var (
	serveurActuel atomic.Pointer[tsnet.Server]
	mu            sync.Mutex
	actuel        etat
	sortie        string
)

func ecrire(maj func(*etat)) {
	mu.Lock()
	defer mu.Unlock()
	maj(&actuel)
	actuel.Heure = time.Now().Format(time.RFC3339)
	b, _ := json.MarshalIndent(actuel, "", " ")
	tmp := sortie + ".tmp"
	if os.WriteFile(tmp, b, 0o600) == nil {
		os.Rename(tmp, sortie)
	}
}

func main() {
	dossier := flag.String("dossier", "", "dossier d'état (clés du réseau privé)")
	port := flag.Int("port", 8765, "port local de Pilote")
	nom := flag.String("nom", "orso", "nom de cet appareil sur le réseau privé")
	gardeStdin := flag.Bool("garde-stdin", false, "s'arrêter quand l'app ferme l'entrée standard (app quittée ou tuée)")
	etatFichier := flag.String("etat", "", "fichier JSON d'état")
	flag.Parse()
	if *gardeStdin {
		go func() {
			io.Copy(io.Discard, os.Stdin)
			os.Exit(0)
		}()
	}
	if *dossier == "" || *etatFichier == "" {
		log.Fatal("il faut --dossier et --etat")
	}
	if err := lancer(*dossier, *etatFichier, *port, *nom); err != nil {
		log.Fatal(err)
	}
}

// lancer démarre le réseau privé et sert Orso dessus ; ne rend la main qu'en cas d'erreur de démarrage.
// Utilisé par le programme autonome (main) et par la bibliothèque intégrée à l'app (bibliotheque.go).
func lancer(dossier, etatFichier string, port int, nom string) error {
	sortie = etatFichier
	os.MkdirAll(dossier, 0o700)
	os.MkdirAll(filepath.Dir(sortie), 0o700)

	s := &tsnet.Server{Dir: dossier, Hostname: nom, Logf: func(string, ...any) {}, UserLogf: func(string, ...any) {}}
	serveurActuel.Store(s)
	defer s.Close()
	if err := s.Start(); err != nil {
		ecrire(func(e *etat) { e.Etat, e.Souci = "Erreur", "démarrage du réseau privé : "+err.Error() })
		return err
	}
	lc, err := s.LocalClient()
	if err != nil {
		return err
	}

	// état, une fois par seconde : le lien de connexion apparaît, puis l'adresse
	go func() {
		for {
			ctx, fin := context.WithTimeout(context.Background(), 5*time.Second)
			st, err := lc.StatusWithoutPeers(ctx)
			fin()
			if err == nil {
				ecrire(func(e *etat) {
					e.Etat, e.Lien = st.BackendState, st.AuthURL
					if st.Self != nil {
						e.Nom = strings.TrimSuffix(st.Self.DNSName, ".")
					}
				})
			}
			time.Sleep(time.Second)
		}
	}()

	cible, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", port))
	proxy := httputil.NewSingleHostReverseProxy(cible)
	proxy.FlushInterval = -1 // flux vidéo et voix : rien en attente

	// seuls les appareils du même compte que ce Mac passent, même si le réseau privé est partagé
	var moi tailcfg.UserID
	garde := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ctx, fin := context.WithTimeout(r.Context(), 5*time.Second)
		qui, err := lc.WhoIs(ctx, r.RemoteAddr)
		fin()
		if moi == 0 {
			if st, e := lc.StatusWithoutPeers(r.Context()); e == nil && st.Self != nil {
				moi = st.Self.UserID
			}
		}
		if err != nil || qui.UserProfile == nil || qui.Node == nil || moi == 0 || qui.UserProfile.ID != moi || qui.Node.IsTagged() {
			http.Error(w, "Accès réservé aux appareils de ton compte.", http.StatusForbidden)
			return
		}
		proxy.ServeHTTP(w, r)
	})

	for {
		// attend la connexion à ton compte, puis demande le certificat HTTPS de l'adresse .ts.net
		ln, err := s.ListenTLS("tcp", ":443")
		if err != nil {
			souci, reglage := err.Error(), ""
			if strings.Contains(souci, "MagicDNS") || strings.Contains(souci, "HTTPS") {
				souci, reglage = "Active MagicDNS et HTTPS dans la page DNS de ton compte Tailscale.", "https://login.tailscale.com/admin/dns"
			}
			ecrire(func(e *etat) { e.HTTPS, e.Souci, e.Reglage = false, souci, reglage })
			time.Sleep(10 * time.Second)
			continue
		}
		if st, err := lc.StatusWithoutPeers(context.Background()); err == nil && st.Self != nil {
			moi = st.Self.UserID
			// le certificat se demande d'habitude à la première visite et prend parfois plus d'une minute :
			// l'iPhone abandonne avant. On le demande tout de suite, et on n'annonce le lien qu'une fois prêt.
			if dom := strings.TrimSuffix(st.Self.DNSName, "."); dom != "" {
				ecrire(func(e *etat) { e.HTTPS, e.Souci = false, "Préparation du certificat HTTPS (jusqu'à une minute)…" })
				for essai := 0; essai < 10; essai++ {
					ctx, fin := context.WithTimeout(context.Background(), 3*time.Minute)
					_, _, err := lc.CertPair(ctx, dom)
					fin()
					if err == nil {
						break
					}
					log.Printf("certificat : %v", err)
					time.Sleep(10 * time.Second)
				}
			}
		}
		ecrire(func(e *etat) { e.HTTPS, e.Souci, e.Reglage = true, "", "" })
		srv := &http.Server{Handler: garde, ReadHeaderTimeout: 10 * time.Second}
		err = srv.Serve(ln)
		ecrire(func(e *etat) { e.HTTPS, e.Souci = false, "partage interrompu : "+fmt.Sprint(err) })
		time.Sleep(3 * time.Second)
	}
}
