package main

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"time"
)

var (
	errBlockedMailHost = errors.New("адрес почтового сервера запрещён политикой безопасности")
	errInvalidMailHost = errors.New("некорректный адрес или порт почтового сервера")
)

var extraBlockedPrefixes = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"),       // "this" network
	netip.MustParsePrefix("100.64.0.0/10"),   // RFC 6598 CGNAT / Tailscale / internal VPC
	netip.MustParsePrefix("192.0.0.0/24"),    // IETF protocol assignments
	netip.MustParsePrefix("192.88.99.0/24"),  // deprecated 6to4 relay
	netip.MustParsePrefix("192.0.2.0/24"),    // TEST-NET-1
	netip.MustParsePrefix("198.18.0.0/15"),   // benchmarking
	netip.MustParsePrefix("198.51.100.0/24"), // TEST-NET-2
	netip.MustParsePrefix("203.0.113.0/24"),  // TEST-NET-3
	netip.MustParsePrefix("240.0.0.0/4"),     // reserved / broadcast
	netip.MustParsePrefix("64:ff9b::/96"),    // NAT64 well-known
	netip.MustParsePrefix("64:ff9b:1::/48"),  // NAT64 local
	netip.MustParsePrefix("100::/64"),        // discard-only
	netip.MustParsePrefix("2001::/23"),       // IETF special-use assignments
	netip.MustParsePrefix("2001:db8::/32"),   // documentation
	netip.MustParsePrefix("2002::/16"),       // 6to4
	netip.MustParsePrefix("3fff::/20"),       // documentation
}

var blockedHostSuffixes = []string{
	".localhost",
	".local",
	".localdomain",
	".internal",
	".lan",
	".home",
	".home.arpa",
	".arpa",
	".corp",
	".intranet",
	".docker",
	".svc",
	".cluster.local",
}

var blockedExactHosts = map[string]bool{
	"localhost":                true,
	"ip6-localhost":            true,
	"ip6-loopback":             true,
	"host.docker.internal":     true,
	"gateway.docker.internal":  true,
	"metadata.google.internal": true,
	"metadata":                 true,
}

func isForbiddenIP(addr netip.Addr) bool {
	if !addr.IsValid() {
		return true
	}
	// Unmap IPv4-in-IPv6 (e.g. ::ffff:127.0.0.1 or ::ffff:169.254.169.254) before checking!
	addr = addr.Unmap()
	if addr.Is6() && !netip.MustParsePrefix("2000::/3").Contains(addr) {
		return true
	}
	if addr.Zone() != "" {
		return true
	}
	if addr.IsLoopback() ||
		addr.IsPrivate() ||
		addr.IsLinkLocalUnicast() ||
		addr.IsLinkLocalMulticast() ||
		addr.IsInterfaceLocalMulticast() ||
		addr.IsMulticast() ||
		addr.IsUnspecified() ||
		!addr.IsGlobalUnicast() {
		return true
	}
	for _, prefix := range extraBlockedPrefixes {
		if prefix.Contains(addr) {
			return true
		}
	}
	return false
}

// validateMailServerHost checks static hostname/IP rules before persisting or connecting.
// It blocks loopback, RFC1918 private networks, link-local/metadata IPs, CGNAT,
// single-label internal Docker/LAN names, and malformed host strings.
func validateMailServerHost(rawHost string) (string, error) {
	host := strings.ToLower(strings.TrimSpace(rawHost))
	host = strings.TrimSuffix(host, ".")
	if host == "" {
		return "", fmt.Errorf("%w: пустой хост", errInvalidMailHost)
	}
	if len(host) > 253 {
		return "", fmt.Errorf("%w: слишком длинный хост", errInvalidMailHost)
	}
	if ip, err := netip.ParseAddr(host); err == nil {
		if isForbiddenIP(ip) {
			return "", errBlockedMailHost
		}
		return ip.Unmap().String(), nil
	}
	if strings.ContainsAny(host, " \t\r\n/:@?#[]\\") {
		return "", fmt.Errorf("%w: недопустимые символы в хосте", errInvalidMailHost)
	}
	if blockedExactHosts[host] {
		return "", errBlockedMailHost
	}
	for _, suffix := range blockedHostSuffixes {
		if strings.HasSuffix(host, suffix) {
			return "", errBlockedMailHost
		}
	}

	// Reject decimal/hex/octal obfuscated IPv4 forms like 2130706433 or 0x7f000001
	if _, err := strconv.ParseUint(host, 0, 64); err == nil {
		return "", errBlockedMailHost
	}
	// Require at least two DNS labels (blocks internal service names like "agent", "calendar", "core", "ollama")
	labels := strings.Split(host, ".")
	if len(labels) < 2 {
		return "", errBlockedMailHost
	}
	allNumeric := true
	for _, label := range labels {
		if len(label) == 0 || len(label) > 63 {
			return "", fmt.Errorf("%w: некорректная метка домена", errInvalidMailHost)
		}
		if label[0] == '-' || label[len(label)-1] == '-' {
			return "", fmt.Errorf("%w: некорректная метка домена", errInvalidMailHost)
		}
		for i := 0; i < len(label); i++ {
			c := label[i]
			isLower := c >= 'a' && c <= 'z'
			isDigit := c >= '0' && c <= '9'
			if !isLower && !isDigit && c != '-' {
				return "", fmt.Errorf("%w: недопустимый символ в домене", errInvalidMailHost)
			}
			if !isDigit {
				allNumeric = false
			}
		}
	}
	// Reject non-standard dotted numeric hosts like 0177.0.0.1 or 127.1
	if allNumeric {
		return "", errBlockedMailHost
	}
	return host, nil
}

func validateIMAPPort(port int) error {
	if port != 993 {
		return fmt.Errorf("%w: IMAP порт должен быть 993 (TLS)", errInvalidMailHost)
	}
	return nil
}

func validateSMTPPort(port int) error {
	if port != 465 && port != 587 {
		return fmt.Errorf("%w: SMTP порт должен быть 465 или 587", errInvalidMailHost)
	}
	return nil
}

type ipResolver interface {
	LookupNetIP(ctx context.Context, network, host string) ([]netip.Addr, error)
}

// safeMailDialer resolves DNS right before dialing, rejects ANY non-global/internal IP
// (defeating DNS rebinding), and dials the validated IP directly while preserving TLS ServerName.
type safeMailDialer struct {
	resolver ipResolver
	timeout  time.Duration
	dialRaw  func(ctx context.Context, network, address string) (net.Conn, error)
}

func newSafeMailDialer(timeout time.Duration) *safeMailDialer {
	if timeout <= 0 {
		timeout = 10 * time.Second
	}
	d := &net.Dialer{Timeout: timeout}
	return &safeMailDialer{
		resolver: net.DefaultResolver,
		timeout:  timeout,
		dialRaw:  d.DialContext,
	}
}

func (d *safeMailDialer) resolvePublicIPs(ctx context.Context, host string) ([]netip.Addr, error) {
	cleanHost, err := validateMailServerHost(host)
	if err != nil {
		return nil, err
	}
	if ip, err := netip.ParseAddr(cleanHost); err == nil {
		if isForbiddenIP(ip) {
			return nil, errBlockedMailHost
		}
		return []netip.Addr{ip.Unmap()}, nil
	}
	resolver := d.resolver
	if resolver == nil {
		resolver = net.DefaultResolver
	}
	ips, err := resolver.LookupNetIP(ctx, "ip", cleanHost+".")
	if err != nil || len(ips) == 0 {
		return nil, fmt.Errorf("не удалось разрешить адрес почтового сервера")
	}
	allowed := make([]netip.Addr, 0, len(ips))
	for _, ip := range ips {
		if isForbiddenIP(ip) {
			return nil, errBlockedMailHost
		}
		allowed = append(allowed, ip.Unmap())
	}
	return allowed, nil
}

func (d *safeMailDialer) dialTCP(ctx context.Context, host string, port int) (net.Conn, error) {
	ips, err := d.resolvePublicIPs(ctx, host)
	if err != nil {
		return nil, err
	}
	dialFn := d.dialRaw
	if dialFn == nil {
		dialFn = (&net.Dialer{Timeout: d.timeout}).DialContext
	}
	var lastErr error
	for _, ip := range ips {
		target := net.JoinHostPort(ip.String(), strconv.Itoa(port))
		conn, err := dialFn(ctx, "tcp", target)
		if err == nil {
			return bindConnectionContext(ctx, conn, d.timeout), nil
		}
		lastErr = err
	}
	if lastErr == nil {
		lastErr = errors.New("не удалось подключиться к почтовому серверу")
	}
	return nil, lastErr
}

func (d *safeMailDialer) dialTLS(ctx context.Context, host string, port int) (net.Conn, error) {
	cleanHost, err := validateMailServerHost(host)
	if err != nil {
		return nil, err
	}
	rawConn, err := d.dialTCP(ctx, cleanHost, port)
	if err != nil {
		return nil, err
	}
	tlsConn := tls.Client(rawConn, &tls.Config{
		ServerName: cleanHost,
		MinVersion: tls.VersionTLS12,
	})
	if err := tlsConn.HandshakeContext(ctx); err != nil {
		rawConn.Close()
		return nil, err
	}
	return tlsConn, nil
}

type contextMailConn struct {
	net.Conn
	stop func() bool
}

func (c *contextMailConn) Close() error {
	c.stop()
	return c.Conn.Close()
}

func bindConnectionContext(ctx context.Context, conn net.Conn, timeout time.Duration) net.Conn {
	deadline, ok := ctx.Deadline()
	if !ok {
		if timeout <= 0 {
			timeout = 10 * time.Second
		}
		deadline = time.Now().Add(timeout)
	}
	_ = conn.SetDeadline(deadline)
	return &contextMailConn{Conn: conn, stop: context.AfterFunc(ctx, func() { _ = conn.Close() })}
}
