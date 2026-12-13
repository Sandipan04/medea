// Package azure implements the minimal slice of Azure Blob Storage that Medea
// needs: generating pure-Go Blob Service SAS URLs for streaming, upload,
// deletion and container usage accounting. No Azure SDK is required, which keeps
// the server binary small and cgo-free.
//
// A storage node stores the storage account name in AccessKey and the base64
// account key in SecretKey. The Endpoint is the blob service base URL
// (https://<account>.blob.core.windows.net) and Bucket is the container name.
package azure

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/xml"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/Sandipan04/medea/server/internal/s3"
)

const (
	// sasVersion is the Blob Service SAS version the canonical string-to-sign
	// layout below follows.
	sasVersion = "2022-11-02"
	// apiVersion is the x-ms-version header expected by the REST API.
	apiVersion = "2022-11-02"
	// defaultTTL is used when a caller passes a non-positive lifetime.
	defaultTTL = 3600
	// SAS expiration is formatted to the second, UTC.
	timeLayout = "2006-01-02T15:04:05Z"
)

// permission sets used by the URL helpers.
const (
	permRead   = "r"  // stream a blob
	permCreate = "cw" // create/write a blob
	permDelete = "d"  // delete a blob
	permList   = "rl" // list a container
)

// StreamURL returns a SAS URL that grants read access to blob for ttlSeconds.
func StreamURL(node s3.StorageNode, blob string, ttlSeconds int) (string, error) {
	return blobURL(node, blob, permRead, ttlSeconds, time.Now().UTC())
}

// UploadURL returns a SAS URL that grants create/write access to blob.
func UploadURL(node s3.StorageNode, blob string, ttlSeconds int) (string, error) {
	return blobURL(node, blob, permCreate, ttlSeconds, time.Now().UTC())
}

// DeleteURL returns a SAS URL that grants delete access to blob.
func DeleteURL(node s3.StorageNode, blob string, ttlSeconds int) (string, error) {
	return blobURL(node, blob, permDelete, ttlSeconds, time.Now().UTC())
}

func blobURL(node s3.StorageNode, blob, permissions string, ttlSeconds int, now time.Time) (string, error) {
	base, container, err := splitNode(node)
	if err != nil {
		return "", err
	}
	blob = strings.TrimPrefix(strings.TrimSpace(blob), "/")
	if blob == "" {
		return "", fmt.Errorf("azure: blob name is empty")
	}

	values, err := sasValues(node, sasOptions{
		Permissions: permissions,
		Resource:    "b",
		Blob:        blob,
		Expiry:      expiryFrom(now, ttlSeconds),
	})
	if err != nil {
		return "", err
	}
	return base + "/" + url.PathEscape(container) + "/" + escapePath(blob) + "?" + values.Encode(), nil
}

type sasOptions struct {
	Permissions string
	Resource    string // "b" (blob) or "c" (container)
	Blob        string // blob name; ignored for container SAS
	Expiry      time.Time
	Protocol    string // defaults to https
}

// sasValues builds the signed query parameters for a service SAS.
func sasValues(node s3.StorageNode, opts sasOptions) (url.Values, error) {
	account := strings.TrimSpace(node.AccessKey)
	container := strings.TrimSpace(node.Bucket)
	keyB64 := strings.TrimSpace(node.SecretKey)
	if account == "" || container == "" || keyB64 == "" {
		return nil, fmt.Errorf("azure: storage credentials are incomplete")
	}
	key, err := base64.StdEncoding.DecodeString(keyB64)
	if err != nil {
		return nil, fmt.Errorf("azure: decode account key: %w", err)
	}

	resource := opts.Resource
	if resource == "" {
		resource = "b"
	}
	protocol := opts.Protocol
	if protocol == "" {
		protocol = "https"
	}
	expiry := opts.Expiry.UTC().Format(timeLayout)

	canonicalizedResource := "/blob/" + account + "/" + container
	if resource == "b" {
		canonicalizedResource += "/" + strings.TrimPrefix(strings.TrimSpace(opts.Blob), "/")
	}

	// Service SAS string-to-sign for sv >= 2020-12-06. Unused optional fields
	// are empty strings but the newlines that separate them are significant.
	stringToSign := strings.Join([]string{
		opts.Permissions,      // sp
		"",                    // st (signed start)
		expiry,                // se (signed expiry)
		canonicalizedResource, // canonicalized resource
		"",                    // signed identifier
		"",                    // signed IP
		protocol,              // spr (signed protocol)
		sasVersion,            // sv (signed version)
		resource,              // sr (signed resource)
		"",                    // signed snapshot time
		"",                    // signed encryption scope
		"",                    // rscc (cache-control)
		"",                    // rscd (content-disposition)
		"",                    // rsce (content-encoding)
		"",                    // rscl (content-language)
		"",                    // rsct (content-type)
	}, "\n")

	mac := hmac.New(sha256.New, key)
	mac.Write([]byte(stringToSign))
	signature := base64.StdEncoding.EncodeToString(mac.Sum(nil))

	values := url.Values{}
	values.Set("sv", sasVersion)
	values.Set("sr", resource)
	values.Set("sp", opts.Permissions)
	values.Set("se", expiry)
	values.Set("spr", protocol)
	values.Set("sig", signature)
	return values, nil
}

func expiryFrom(now time.Time, ttlSeconds int) time.Time {
	if ttlSeconds <= 0 {
		ttlSeconds = defaultTTL
	}
	return now.Add(time.Duration(ttlSeconds) * time.Second)
}

// splitNode validates and normalizes a node's endpoint and container.
func splitNode(node s3.StorageNode) (base, container string, err error) {
	base = strings.TrimRight(strings.TrimSpace(node.Endpoint), "/")
	container = strings.TrimSpace(node.Bucket)
	if base == "" {
		return "", "", fmt.Errorf("azure: storage endpoint is empty")
	}
	if container == "" {
		return "", "", fmt.Errorf("azure: storage container is empty")
	}
	if _, err := url.Parse(base); err != nil {
		return "", "", fmt.Errorf("azure: parse endpoint: %w", err)
	}
	return base, container, nil
}

// escapePath percent-encodes each segment of a blob path, preserving "/".
func escapePath(p string) string {
	segments := strings.Split(p, "/")
	for i, segment := range segments {
		segments[i] = url.PathEscape(segment)
	}
	return strings.Join(segments, "/")
}

// containerListResult models the subset of the List Blobs XML we read.
type containerListResult struct {
	Blobs struct {
		Blob []struct {
			Properties struct {
				ContentLength int64 `xml:"Content-Length"`
			} `xml:"Properties"`
		} `xml:"Blob"`
	} `xml:"Blobs"`
	NextMarker string `xml:"NextMarker"`
}

// ContainerBytes sums the sizes of every blob in the node's container by walking
// the List Blobs REST API, following NextMarker pagination.
func ContainerBytes(client *http.Client, node s3.StorageNode) (int64, error) {
	if client == nil {
		client = &http.Client{Timeout: 30 * time.Second}
	}
	base, container, err := splitNode(node)
	if err != nil {
		return 0, err
	}

	var total int64
	marker := ""
	for {
		values, err := sasValues(node, sasOptions{
			Permissions: permList,
			Resource:    "c",
			Expiry:      expiryFrom(time.Now().UTC(), defaultTTL),
		})
		if err != nil {
			return 0, err
		}
		values.Set("restype", "container")
		values.Set("comp", "list")
		if marker != "" {
			values.Set("marker", marker)
		}

		requestURL := base + "/" + url.PathEscape(container) + "?" + values.Encode()
		req, err := http.NewRequest(http.MethodGet, requestURL, nil)
		if err != nil {
			return 0, fmt.Errorf("azure: build list request: %w", err)
		}
		req.Header.Set("x-ms-version", apiVersion)

		resp, err := client.Do(req)
		if err != nil {
			return 0, fmt.Errorf("azure: list container: %w", err)
		}
		data, readErr := io.ReadAll(resp.Body)
		resp.Body.Close()
		if readErr != nil {
			return 0, fmt.Errorf("azure: read list response: %w", readErr)
		}
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			return 0, fmt.Errorf("azure: list container: unexpected status %d", resp.StatusCode)
		}

		var result containerListResult
		if err := xml.Unmarshal(data, &result); err != nil {
			return 0, fmt.Errorf("azure: decode list response: %w", err)
		}
		for _, blob := range result.Blobs.Blob {
			total += blob.Properties.ContentLength
		}
		if result.NextMarker == "" {
			break
		}
		marker = result.NextMarker
	}
	return total, nil
}

// DeleteObjects removes every key from the node's container. Missing blobs are
// treated as success; the combined error of any real failures is returned.
func DeleteObjects(client *http.Client, node s3.StorageNode, keys []string) error {
	if client == nil {
		client = &http.Client{Timeout: 30 * time.Second}
	}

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
		if err := deleteObject(client, node, key); err != nil {
			failures = append(failures, err.Error())
		}
	}
	if len(failures) > 0 {
		return fmt.Errorf("azure: delete objects: %s", strings.Join(failures, "; "))
	}
	return nil
}

func deleteObject(client *http.Client, node s3.StorageNode, key string) error {
	requestURL, err := DeleteURL(node, key, defaultTTL)
	if err != nil {
		return err
	}
	req, err := http.NewRequest(http.MethodDelete, requestURL, nil)
	if err != nil {
		return fmt.Errorf("azure: build delete request: %w", err)
	}
	req.Header.Set("x-ms-version", apiVersion)

	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("azure: delete %q: %w", key, err)
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, resp.Body)

	if resp.StatusCode == http.StatusNotFound {
		return nil
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("azure: delete %q: unexpected status %d", key, resp.StatusCode)
	}
	return nil
}
