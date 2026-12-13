package s3

import (
	"encoding/xml"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"time"
)

const defaultDeleteTimeout = 30 * time.Second

// DeleteObject issues a SigV4-signed (Authorization header) DELETE for a single
// object. A 404 is treated as success so retries stay idempotent.
func DeleteObject(node StorageNode, key string) error {
	return DeleteObjectWithClient(nil, node, key)
}

// DeleteObjectWithClient is DeleteObject with an injectable HTTP client, which
// keeps the helper usable from tests and callers that need a custom transport.
func DeleteObjectWithClient(client *http.Client, node StorageNode, key string) error {
	if client == nil {
		client = &http.Client{Timeout: defaultDeleteTimeout}
	}
	key = strings.TrimSpace(key)
	if key == "" {
		return fmt.Errorf("s3: object key is empty")
	}

	req, err := newSignedRequest(http.MethodDelete, node, key, nil, time.Now().UTC())
	if err != nil {
		return err
	}

	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("s3: delete %q: %w", key, err)
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, resp.Body)

	if resp.StatusCode == http.StatusNotFound {
		return nil
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("s3: delete %q: unexpected status %d", key, resp.StatusCode)
	}
	return nil
}

// DeleteObjects deletes several keys, de-duplicating them. Every key is
// attempted so one missing object cannot block the rest of the cleanup; the
// combined failure is returned at the end.
func DeleteObjects(node StorageNode, keys []string) error {
	return DeleteObjectsWithClient(nil, node, keys)
}

// DeleteObjectsWithClient is DeleteObjects with an injectable HTTP client.
func DeleteObjectsWithClient(client *http.Client, node StorageNode, keys []string) error {
	seen := make(map[string]struct{}, len(keys))
	failures := make([]string, 0)
	for _, key := range keys {
		key = strings.TrimSpace(key)
		if key == "" {
			continue
		}
		if _, ok := seen[key]; ok {
			continue
		}
		seen[key] = struct{}{}
		if err := DeleteObjectWithClient(client, node, key); err != nil {
			failures = append(failures, err.Error())
		}
	}
	if len(failures) > 0 {
		return fmt.Errorf("s3: delete objects: %s", strings.Join(failures, "; "))
	}
	return nil
}

type listBucketResult struct {
	Contents []struct {
		Key string `xml:"Key"`
	} `xml:"Contents"`
	IsTruncated           bool   `xml:"IsTruncated"`
	NextContinuationToken string `xml:"NextContinuationToken"`
}

// ListObjectKeys returns every key under prefix using a signed ListObjectsV2
// request, following continuation tokens until the listing is exhausted.
func ListObjectKeys(node StorageNode, prefix string) ([]string, error) {
	return ListObjectKeysWithClient(nil, node, prefix)
}

// ListObjectKeysWithClient is ListObjectKeys with an injectable HTTP client.
func ListObjectKeysWithClient(client *http.Client, node StorageNode, prefix string) ([]string, error) {
	if client == nil {
		client = &http.Client{Timeout: defaultDeleteTimeout}
	}

	keys := make([]string, 0)
	token := ""
	for {
		query := map[string]string{"list-type": "2"}
		if prefix != "" {
			query["prefix"] = prefix
		}
		if token != "" {
			query["continuation-token"] = token
		}

		req, err := newSignedRequest(http.MethodGet, node, "", query, time.Now().UTC())
		if err != nil {
			return nil, err
		}
		resp, err := client.Do(req)
		if err != nil {
			return nil, fmt.Errorf("s3: list %q: %w", prefix, err)
		}
		data, readErr := io.ReadAll(resp.Body)
		resp.Body.Close()
		if readErr != nil {
			return nil, fmt.Errorf("s3: read list response: %w", readErr)
		}
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			return nil, fmt.Errorf("s3: list %q: unexpected status %d", prefix, resp.StatusCode)
		}

		var result listBucketResult
		if err := xml.Unmarshal(data, &result); err != nil {
			return nil, fmt.Errorf("s3: decode list response: %w", err)
		}
		for _, obj := range result.Contents {
			keys = append(keys, obj.Key)
		}
		if !result.IsTruncated || result.NextContinuationToken == "" {
			break
		}
		token = result.NextContinuationToken
	}
	return keys, nil
}

// DeletePrefix removes every object under prefix (for example an item folder
// containing a video and its sidecar subtitles/audio).
func DeletePrefix(node StorageNode, prefix string) error {
	keys, err := ListObjectKeys(node, prefix)
	if err != nil {
		return err
	}
	return DeleteObjects(node, keys)
}

// newSignedRequest builds a path-style request whose Authorization header is
// signed with AWS Signature Version 4, session-token free (Garage compatible).
func newSignedRequest(method string, node StorageNode, objectKey string, query map[string]string, now time.Time) (*http.Request, error) {
	if strings.TrimSpace(node.Endpoint) == "" {
		return nil, fmt.Errorf("s3: storage endpoint is empty")
	}
	if strings.TrimSpace(node.Bucket) == "" {
		return nil, fmt.Errorf("s3: storage bucket is empty")
	}
	if strings.TrimSpace(node.AccessKey) == "" || node.SecretKey == "" {
		return nil, fmt.Errorf("s3: storage credentials are incomplete")
	}

	region := node.Region
	if region == "" {
		region = "us-east-1"
	}

	endpoint, err := url.Parse(strings.TrimRight(node.Endpoint, "/"))
	if err != nil {
		return nil, fmt.Errorf("s3: parse endpoint: %w", err)
	}
	scheme := endpoint.Scheme
	if scheme == "" {
		scheme = "https"
	}

	host := hostHeader(endpoint)
	var canonicalURI string
	if objectKey != "" {
		canonicalURI = canonicalPath(endpoint, node.Bucket, objectKey)
	} else {
		canonicalURI = strings.TrimRight(endpoint.EscapedPath(), "/") + "/" + uriEncode(node.Bucket, true)
	}

	amzDate := now.UTC().Format("20060102T150405Z")
	dateStamp := now.UTC().Format("20060102")
	scope := strings.Join([]string{dateStamp, region, service, "aws4_request"}, "/")
	payloadHash := sha256Hex("")

	canonicalHeadersMap := map[string]string{
		"host":                 host,
		"x-amz-content-sha256": payloadHash,
		"x-amz-date":           amzDate,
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

	if query == nil {
		query = map[string]string{}
	}
	canonicalQuery := canonicalQueryString(query)

	canonicalRequest := strings.Join([]string{
		method,
		canonicalURI,
		canonicalQuery,
		canonicalHeaders.String(), // already ends with "\n"
		signedHeaders,
		payloadHash,
	}, "\n")

	stringToSign := strings.Join([]string{
		algorithm,
		amzDate,
		scope,
		sha256Hex(canonicalRequest),
	}, "\n")

	signingKey := deriveSigningKey(node.SecretKey, dateStamp, region, service)
	signature := fmt.Sprintf("%x", hmacSHA256(signingKey, stringToSign))

	authorization := fmt.Sprintf(
		"%s Credential=%s/%s, SignedHeaders=%s, Signature=%s",
		algorithm, node.AccessKey, scope, signedHeaders, signature,
	)

	decodedPath, err := url.PathUnescape(canonicalURI)
	if err != nil {
		decodedPath = canonicalURI
	}
	u := &url.URL{Scheme: scheme, Host: host, Path: decodedPath, RawPath: canonicalURI, RawQuery: canonicalQuery}

	req, err := http.NewRequest(method, u.String(), nil)
	if err != nil {
		return nil, fmt.Errorf("s3: build request: %w", err)
	}
	req.Host = host
	req.Header.Set("X-Amz-Date", amzDate)
	req.Header.Set("X-Amz-Content-Sha256", payloadHash)
	req.Header.Set("Authorization", authorization)
	return req, nil
}
