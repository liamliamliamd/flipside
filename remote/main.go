// flipside-remote serves the switch as a web page on its own Tailscale device.
//
// It uses Tailscale's userspace networking, so it never touches the Mac's routes and stays reachable while the
// Mullvad app is connected and the main Tailscale is off. Flipside starts it and talks to it in lines of text:
//
//	stdin   state tailscale|mullvad|off ready|moving [TailRemote address]
//	stdout  login <url>, online <name>, offline, flip tailscale|mullvad
//
// Helpers on the same tailnet find each other by name, so one page can switch every Mac that runs Flipside.
// It exits when stdin closes, so it can't outlive Flipside.
package main

import (
	"bufio"
	"context"
	_ "embed"
	"encoding/json"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/envknob"
	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tsnet"
)

//go:embed page.html
var page []byte

//go:embed switch.webp
var photo []byte

type state struct {
	Side   string `json:"side"`
	Moving bool   `json:"moving"`
	Remote string `json:"remote,omitempty"` // where TailRemote answers, if it runs there
}

var (
	mu      sync.Mutex
	current = state{Side: "tailscale", Moving: true}
)

// The first helper on a tailnet is called flipside, so the page is at http://flipside. Others are flipside-<Mac>.
const (
	short  = "flipside"
	prefix = short + "-"
)

// device is one Mac in the page's list.
type device struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	state
}

// fleet is the other Macs that run Flipside.
type fleet interface {
	list() []device
	flip(ctx context.Context, id, side string) error
}

type server struct {
	self  func() string // this device's ID
	name  string        // this Mac
	fleet fleet

	// allowed reports whether a request comes from the owner of this Mac.
	allowed func(*http.Request) bool
	flip    func(side string)
}

func (s server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	h := w.Header()
	h.Set("Cache-Control", "no-store")
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Content-Security-Policy", "default-src 'none'; img-src 'self'; connect-src 'self'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; frame-ancestors 'none'")
	if !s.allowed(r) {
		http.Error(w, "Not allowed", http.StatusForbidden)
		return
	}
	switch r.Method + " " + r.URL.Path {
	case "GET /":
		h.Set("Content-Type", "text/html; charset=utf-8")
		w.Write(page)
	case "GET /switch.webp":
		h.Set("Content-Type", "image/webp")
		h.Set("Cache-Control", "max-age=86400")
		w.Write(photo)
	case "GET /state": // for the other helpers
		h.Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(device{Name: s.name, state: now()})
	case "GET /devices": // this Mac first
		id := s.self()
		h.Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(append([]device{{id, s.name, now()}}, s.fleet.list()...))
	case "POST /flip":
		// Other websites can't add this header, so they can't flip the switch from your browser.
		to := r.Header.Get("X-Flipside")
		if to != "tailscale" && to != "mullvad" {
			http.Error(w, "Bad request", http.StatusBadRequest)
			return
		}
		if id := r.URL.Query().Get("device"); id != "" && id != s.self() {
			if err := s.fleet.flip(r.Context(), id, to); err != nil {
				http.Error(w, "Can't reach that Mac", http.StatusBadGateway)
				return
			}
		} else {
			s.flip(to)
		}
		w.WriteHeader(http.StatusNoContent)
	default:
		http.NotFound(w, r)
	}
}

func parse(line string) (state, bool) {
	f := strings.Fields(line)
	if len(f) < 3 || f[0] != "state" {
		return state{}, false
	}
	s := state{Side: f[1], Moving: f[2] == "moving"}
	if len(f) == 4 {
		s.Remote = tailRemote(f[3])
	}
	return s, true
}

// tailRemote returns the address if it is TailRemote's usual one on a tailnet, or else nothing.
func tailRemote(address string) string {
	u, err := url.Parse(address)
	if err != nil || u.Scheme != "https" || u.User != nil || u.Port() != "7443" || !strings.HasSuffix(u.Hostname(), ".ts.net") {
		return ""
	}
	return "https://" + u.Host + "/"
}

func now() state { mu.Lock(); defer mu.Unlock(); return current }

// ownHost reports whether host is one of this device's names. It stops other domains from being pointed at the page.
func ownHost(host string, st *ipnstate.Status) bool {
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	host = strings.ToLower(strings.Trim(host, "[]."))
	if st == nil || st.Self == nil {
		return false
	}
	name := strings.ToLower(strings.TrimSuffix(st.Self.DNSName, "."))
	if name != "" && (host == name || host == label(name)) {
		return true
	}
	for _, ip := range st.Self.TailscaleIPs {
		if host == ip.String() {
			return true
		}
	}
	return false
}

// owner allows only devices signed in as the same person as this one. Shared and tagged devices are refused.
func owner(lc *local.Client) func(*http.Request) bool {
	return func(r *http.Request) bool {
		ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
		defer cancel()
		st, err := lc.StatusWithoutPeers(ctx)
		if err != nil || !ownHost(r.Host, st) {
			return false
		}
		who, err := lc.WhoIs(ctx, r.RemoteAddr)
		return err == nil && who.Node != nil && !who.Node.IsTagged() && who.UserProfile != nil &&
			!st.Self.UserID.IsZero() && who.UserProfile.ID == st.Self.UserID
	}
}

// free reports whether no other device on the tailnet has the short name.
func free(st *ipnstate.Status) bool {
	for _, p := range st.Peer {
		if label(p.DNSName) == short {
			return false
		}
	}
	return true
}

func choose(lc *local.Client, long string) string {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	st, err := lc.Status(ctx)
	if err != nil || st.Self == nil {
		return ""
	}
	if free(st) {
		return short
	}
	return long
}

func rename(lc *local.Client, to string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_, err := lc.EditPrefs(ctx, &ipn.MaskedPrefs{Prefs: ipn.Prefs{Hostname: to}, HostnameSet: true})
	return err
}

func main() {
	if len(os.Args) != 3 {
		log.Fatal("usage: flipside-remote <state folder> <name of this Mac>")
	}
	var out sync.Mutex
	say := func(line string) { out.Lock(); defer out.Unlock(); fmt.Println(line) }

	go func() {
		in := bufio.NewScanner(os.Stdin)
		for in.Scan() {
			if s, ok := parse(in.Text()); ok {
				mu.Lock()
				current = s
				mu.Unlock()
			}
		}
		os.Exit(0)
	}()

	envknob.SetNoLogsNoSupport() // no diagnostics to Tailscale
	quiet := func(string, ...any) {}
	saved := filepath.Join(os.Args[1], "hostname")
	hostname := prefix + os.Args[2]
	if b, err := os.ReadFile(saved); err == nil && string(b) == short {
		hostname = short
	}
	ts := &tsnet.Server{Hostname: hostname, Dir: os.Args[1], Logf: quiet, UserLogf: quiet}
	l, err := ts.Listen("tcp", ":80")
	if err != nil {
		log.Fatal(err)
	}
	lc, err := ts.LocalClient()
	if err != nil {
		log.Fatal(err)
	}
	go func() {
		online := 0
		for last := ""; ; time.Sleep(2 * time.Second) {
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			st, err := lc.StatusWithoutPeers(ctx)
			cancel()
			line := "offline"
			switch {
			case err != nil:
			case st.BackendState == "NeedsLogin" && st.AuthURL != "":
				line = "login " + st.AuthURL
			case st.BackendState == "Running" && st.Self != nil && st.Self.Online:
				line = "online " + strings.TrimSuffix(st.Self.DNSName, ".")
				// Settle the name once, when the list of devices has arrived.
				if online++; online == 3 {
					if want := choose(lc, prefix+os.Args[2]); want != "" && want != hostname && rename(lc, want) == nil {
						hostname = want
						os.WriteFile(saved, []byte(want), 0o600)
					}
				}
			}
			if line != last {
				say(line)
				last = line
			}
		}
	}()
	self := func() string {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if st, err := lc.StatusWithoutPeers(ctx); err == nil && st.Self != nil {
			return label(st.Self.DNSName)
		}
		return prefix + os.Args[2]
	}
	srv := &http.Server{Handler: server{self, os.Args[2], &tailnet{lc: lc, http: ts.HTTPClient(), known: map[string]*peer{}}, owner(lc), func(side string) { say("flip " + side) }}, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 2 * time.Minute}
	log.Fatal(srv.Serve(l))
}
