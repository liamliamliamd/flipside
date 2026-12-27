package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"sort"
	"strings"
	"sync"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/ipn/ipnstate"
)

type peer struct {
	ip      string
	name    string
	state   state
	seen    time.Time // last answer
	loading bool
}

// tailnet finds the other helpers through Tailscale. Each one checks for itself who is asking.
type tailnet struct {
	lc     *local.Client
	http   *http.Client
	mu     sync.Mutex
	known  map[string]*peer
	listed time.Time
}

// label is the first part of a DNS name.
func label(dns string) string { l, _, _ := strings.Cut(strings.ToLower(dns), "."); return l }

// helpers picks the Flipside devices that are online and belong to the owner of this one.
func helpers(st *ipnstate.Status) map[string]string {
	found := map[string]string{}
	if st == nil || st.Self == nil || st.Self.UserID.IsZero() {
		return found
	}
	for _, p := range st.Peer {
		id := label(p.DNSName)
		if (id == short || strings.HasPrefix(id, prefix)) && p.Online && !p.IsTagged() && p.UserID == st.Self.UserID && len(p.TailscaleIPs) > 0 {
			found[id] = p.TailscaleIPs[0].String()
		}
	}
	return found
}

func (t *tailnet) find() {
	t.mu.Lock()
	fresh := time.Since(t.listed) < 5*time.Second
	if !fresh {
		t.listed = time.Now()
	}
	t.mu.Unlock()
	if fresh {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	st, err := t.lc.Status(ctx)
	if err != nil {
		return
	}
	found := helpers(st)
	t.mu.Lock()
	defer t.mu.Unlock()
	for id := range t.known {
		if found[id] == "" {
			delete(t.known, id)
		}
	}
	for id, ip := range found {
		if t.known[id] == nil {
			t.known[id] = &peer{}
		}
		t.known[id].ip = ip
	}
}

// list answers at once with what is known, and asks the others again in the background.
func (t *tailnet) list() []device {
	t.find()
	t.mu.Lock()
	defer t.mu.Unlock()
	all := []device{}
	for id, p := range t.known {
		if !p.loading {
			p.loading = true
			go t.load(p, p.ip)
		}
		if time.Since(p.seen) < 15*time.Second {
			all = append(all, device{id, p.name, p.state})
		}
	}
	sort.Slice(all, func(i, j int) bool { return all[i].ID < all[j].ID })
	return all
}

func (t *tailnet) load(p *peer, ip string) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	var s device
	err := t.ask(ctx, http.MethodGet, "http://"+ip+"/state", "", &s)
	t.mu.Lock()
	defer t.mu.Unlock()
	p.loading = false
	if err == nil {
		s.Remote = tailRemote(s.Remote)
		p.name, p.state, p.seen = s.Name, s.state, time.Now()
		if p.name == "" {
			p.name = "Mac"
		}
	}
}

func (t *tailnet) flip(ctx context.Context, id, side string) error {
	t.mu.Lock()
	p := t.known[id]
	ip := ""
	if p != nil {
		ip = p.ip
	}
	t.mu.Unlock()
	if ip == "" {
		return errors.New("unknown device")
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	return t.ask(ctx, http.MethodPost, "http://"+ip+"/flip", side, nil)
}

func (t *tailnet) ask(ctx context.Context, method, url, side string, into any) error {
	r, err := http.NewRequestWithContext(ctx, method, url, nil)
	if err != nil {
		return err
	}
	if side != "" {
		r.Header.Set("X-Flipside", side)
	}
	w, err := t.http.Do(r)
	if err != nil {
		return err
	}
	defer w.Body.Close()
	if w.StatusCode/100 != 2 {
		return fmt.Errorf("status %d", w.StatusCode)
	}
	if into == nil {
		return nil
	}
	return json.NewDecoder(io.LimitReader(w.Body, 1024)).Decode(into)
}
