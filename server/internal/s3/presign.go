// Package s3 implements the small slice of AWS S3 that Medea needs: generating
// SigV4 query-string presigned URLs for path-style requests (Garage).
//
// Video bytes never pass through the hub server. The server only mints short
// lived URLs so clients can stream from (and upload to) the object store
// directly.
package s3

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"time"
)

// StorageNode is a single registered S3-compatible backend. It mirrors the
// storage_nodes table but is intentionally dependency free so it can be used
// from the API layer and the presigner without importing the database package.
type StorageNode struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Type      string `json:"type"`
	Endpoint  string `json:"endpoint"`
	Bucket    string `json:"bucket"`
	Region    string `json:"region"`
	AccessKey string `json:"accessKey"`
	SecretKey string `json:"secretKey,omitempty"`
	PathStyle bool   `json:"pathStyle"`
	// MaxStorageBytes is an optional upload/transfer quota for this node. A nil
	// value means unlimited storage.
	MaxStorageBytes *int64 `json:"maxStorageBytes,omitempty"`
	CreatedAt       string `json:"createdAt,omitempty"`
}

const (
	algorithm       = "AWS4-HMAC-SHA256"
	service         = "s3"
	unsignedPayload = "UNSIGNED-PAYLOAD"
	maxExpiry       = 7 * 24 * 60 * 60 // 7 days, the SigV4 maximum.
	defaultExpiry   = 3600
)

// PresignURL returns a presigned URL for method (GET or PUT) against node.
//
// Only the host header is signed, which is enough for Garage and keeps the URL
// usable straight from libmpv (GET) or a plain HTTP PUT upload.
func PresignURL(method string, node StorageNode, objectKey string, expirySeconds int) (string, error) {
	return PresignURLWithHeaders(method, node, objectKey, expirySeconds, nil)
}

// PresignURLWithHeaders signs additional headers (for example Content-Type on a
// PUT) alongside host. The caller must send those headers verbatim or the
// signature will be rejected by the object store.
func PresignURLWithHeaders(
	method string,
	node StorageNode,
	objectKey string,
	expirySeconds int,
	headers map[string]string,
) (string, error) {
	return presignAt(method, node, objectKey, expirySeconds, headers, time.Now().UTC())
}

func presignAt(
	method string,
	node StorageNode,
	objectKey string,
	expirySeconds int,
	headers map[string]string,
	now time.Time,
) (string, error) {
	if method == "" {
		method = "GET"
	}
	method = strings.ToUpper(method)
	if method != "GET" && method != "PUT" && method != "HEAD" && method != "DELETE" {
		return "", fmt.Errorf("s3: unsupported method %q", method)
	}
	if strings.TrimSpace(node.Endpoint) == "" {
		return "", fmt.Errorf("s3: storage endpoint is empty")
	}
	if strings.TrimSpace(node.Bucket) == "" {
		return "", fmt.Errorf("s3: storage bucket is empty")
	}
	if strings.TrimSpace(node.AccessKey) == "" || node.SecretKey == "" {
		return "", fmt.Errorf("s3: storage credentials are incomplete")
	}
	if objectKey == "" {
		return "", fmt.Errorf("s3: object key is empty")
	}

	if expirySeconds <= 0 {
		expirySeconds = defaultExpiry
	}
	if expirySeconds > maxExpiry {
		expirySeconds = maxExpiry
	}

	region := node.Region
	if region == "" {
		region = "us-east-1"
	}

	endpoint, err := url.Parse(strings.TrimRight(node.Endpoint, "/"))
	if err != nil {
		return "", fmt.Errorf("s3: parse endpoint: %w", err)
	}
	scheme := endpoint.Scheme
	if scheme == "" {
		scheme = "https"
	}

	host := hostHeader(endpoint)
	canonicalURI := canonicalPath(endpoint, node.Bucket, objectKey)

	amzDate := now.UTC().Format("20060102T150405Z")
	dateStamp := now.UTC().Format("20060102")
	scope := strings.Join([]string{dateStamp, region, service, "aws4_request"}, "/")

	// Canonical headers: host plus any caller-supplied headers, lower-cased and
	// sorted by name.
	canonicalHeadersMap := map[string]string{"host": host}
	for name, value := range headers {
		canonicalHeadersMap[strings.ToLower(name)] = normalizeHeaderValue(value)
	}
	headerNames := make([]string, 0, len(canonicalHeadersMap))
	for name := range canonicalHeadersMap {
		headerNames = append(headerNames, name)
	}
	sort.Strings(headerNames)

	var canonicalHeaders strings.Builder
	for _, name := range headerNames {
		canonicalHeaders.WriteString(name)
		canonicalHeaders.WriteByte(':')
		canonicalHeaders.WriteString(canonicalHeadersMap[name])
		canonicalHeaders.WriteByte('\n')
	}
	signedHeaders := strings.Join(headerNames, ";")

	query := map[string]string{
		"X-Amz-Algorithm":     algorithm,
		"X-Amz-Credential":    node.AccessKey + "/" + scope,
		"X-Amz-Date":          amzDate,
		"X-Amz-Expires":       strconv.Itoa(expirySeconds),
		"X-Amz-SignedHeaders": signedHeaders,
	}
	canonicalQuery := canonicalQueryString(query)

	canonicalRequest := strings.Join([]string{
		method,
		canonicalURI,
		canonicalQuery,
		canonicalHeaders.String(), // already ends with "\n"
		signedHeaders,
		unsignedPayload,
	}, "\n")

	stringToSign := strings.Join([]string{
		algorithm,
		amzDate,
		scope,
		sha256Hex(canonicalRequest),
	}, "\n")

	signingKey := deriveSigningKey(node.SecretKey, dateStamp, region, service)
	signature := hex.EncodeToString(hmacSHA256(signingKey, stringToSign))

	finalQuery := canonicalQueryString(withSignature(query, signature))
	return scheme + "://" + host + canonicalURI + "?" + finalQuery, nil
}

// canonicalPath builds the path-style canonical URI: <prefix>/<bucket>/<key>.
// The key is percent-encoded per RFC 3986 but keeps its "/" separators.
func canonicalPath(endpoint *url.URL, bucket, objectKey string) string {
	prefix := strings.TrimRight(endpoint.EscapedPath(), "/")
	return prefix + "/" + uriEncode(bucket, true) + "/" + uriEncode(objectKey, false)
}

func hostHeader(endpoint *url.URL) string {
	host := endpoint.Host
	if endpoint.User != nil {
		if at := strings.LastIndex(host, "@"); at >= 0 {
			host = host[at+1:]
		}
	}
	// Drop an explicit default port so the signed Host matches what clients send.
	if port := endpoint.Port(); port != "" {
		if (endpoint.Scheme == "https" && port == "443") || (endpoint.Scheme == "http" && port == "80") {
			host = strings.TrimSuffix(host, ":"+port)
		}
	}
	return host
}

func normalizeHeaderValue(value string) string {
	return strings.Join(strings.Fields(value), " ")
}

// uriEncode percent-encodes input using the RFC 3986 unreserved set. When
// encodeSlash is false, "/" is preserved so object keys keep their structure.
func uriEncode(input string, encodeSlash bool) string {
	const hexDigits = "0123456789ABCDEF"
	var b strings.Builder
	b.Grow(len(input))
	for i := 0; i < len(input); i++ {
		c := input[i]
		switch {
		case c >= 'A' && c <= 'Z', c >= 'a' && c <= 'z', c >= '0' && c <= '9',
			c == '-', c == '_', c == '.', c == '~':
			b.WriteByte(c)
		case c == '/' && !encodeSlash:
			b.WriteByte(c)
		default:
			b.WriteByte('%')
			b.WriteByte(hexDigits[c>>4])
			b.WriteByte(hexDigits[c&0x0F])
		}
	}
	return b.String()
}

func canonicalQueryString(params map[string]string) string {
	type pair struct{ key, value string }
	pairs := make([]pair, 0, len(params))
	for k, v := range params {
		pairs = append(pairs, pair{uriEncode(k, true), uriEncode(v, true)})
	}
	sort.Slice(pairs, func(i, j int) bool {
		if pairs[i].key == pairs[j].key {
			return pairs[i].value < pairs[j].value
		}
		return pairs[i].key < pairs[j].key
	})
	parts := make([]string, len(pairs))
	for i, p := range pairs {
		parts[i] = p.key + "=" + p.value
	}
	return strings.Join(parts, "&")
}

func withSignature(params map[string]string, signature string) map[string]string {
	out := make(map[string]string, len(params)+1)
	for k, v := range params {
		out[k] = v
	}
	out["X-Amz-Signature"] = signature
	return out
}

func sha256Hex(input string) string {
	sum := sha256.Sum256([]byte(input))
	return hex.EncodeToString(sum[:])
}

func hmacSHA256(key []byte, data string) []byte {
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte(data))
	return mac.Sum(nil)
}

func deriveSigningKey(secret, dateStamp, region, serviceName string) []byte {
	kDate := hmacSHA256([]byte("AWS4"+secret), dateStamp)
	kRegion := hmacSHA256(kDate, region)
	kService := hmacSHA256(kRegion, serviceName)
	return hmacSHA256(kService, "aws4_request")
}
