// Command refresh-store-scene prepares the friends shown in the App Store
// screenshots, screenshotcharacter02 to 07, for a sign-in to
// screenshotcharacter01 on a new device. It signs in to each account on the
// production server and:
//
//   - sends the account's place in Thousand Oaks to every friend the account
//     shares with, as the app does;
//   - sends the account's avatar, from its backup, to screenshotcharacter01
//     as an avatar_update message.
//
// A device gets friends' avatars from avatar_update messages, which the
// scene accounts don't send on their own because they aren't signed in
// anywhere. The messages wait on the server until screenshotcharacter01's
// next sign-in retrieves them, and a device that is already signed in to
// screenshotcharacter01 can retrieve them first.
//
// The password is read from ZOOD_TEST_PASSWORD; tools/refresh-store-scene.sh
// sets it from test-accounts.env.
package main

import (
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"mime/multipart"
	"net/http"
	"net/textproto"
	"net/url"
	"os"
	"strings"
	"time"

	"golang.org/x/crypto/argon2"
	"golang.org/x/crypto/nacl/box"
	"golang.org/x/crypto/nacl/secretbox"
)

const apiURL = "https://api.zood.xyz/1/"

// The viewer is the account the screenshots are taken from.
const viewer = "screenshotcharacter01"

// A place is where an account appears in the App Store screenshots.
type place struct {
	username  string
	latitude  float64
	longitude float64
}

// The places are the same as in MichaelTests/StoreSceneTests.swift, which
// sets up the screenshots' scene.
var places = []place{
	{"screenshotcharacter02", 34.173067, -118.847932},
	{"screenshotcharacter03", 34.163438, -118.824188},
	{"screenshotcharacter04", 34.151675, -118.825544},
	{"screenshotcharacter05", 34.157673, -118.828853},
	{"screenshotcharacter06", 34.187691, -118.873862},
	{"screenshotcharacter07", 34.197719, -118.868074},
}

func main() {
	log.SetFlags(0)
	password := os.Getenv("ZOOD_TEST_PASSWORD")
	if password == "" {
		log.Fatal("ZOOD_TEST_PASSWORD isn't set")
	}

	failed := false
	for _, p := range places {
		if err := refresh(p, password); err != nil {
			log.Printf("%s: %v", p.username, err)
			failed = true
		}
	}
	if failed {
		os.Exit(1)
	}
}

// refresh signs in to p's account, sends its location and sends its avatar
// to the viewer.
func refresh(p place, password string) error {
	s, err := logIn(p.username, password)
	if err != nil {
		return err
	}
	backup, err := s.backup()
	if err != nil {
		return err
	}
	users := make(map[string]snapshotUser)
	for _, u := range backup.Users {
		users[string(u.UserID)] = u
	}

	recipients, err := sendLocation(p, s, backup, users)
	if err != nil {
		return err
	}
	log.Printf("%s: location sent to %s", p.username, strings.Join(recipients, ", "))

	if err := sendAvatar(s, backup, users); err != nil {
		return err
	}
	log.Printf("%s: avatar sent to %s", p.username, viewer)
	return nil
}

// sendAvatar sends the account's avatar from backup to the viewer, who must
// be a friend of the account.
func sendAvatar(s *session, backup *snapshot, users map[string]snapshotUser) error {
	if backup.Avatar == nil {
		return errors.New("the backup has no avatar (tools/integration-test.sh --store-scene sets it)")
	}
	var viewerUser *snapshotUser
	for _, f := range backup.Friends {
		user, ok := users[string(f.UserID)]
		if ok && user.Username == viewer {
			viewerUser = &user
		}
	}
	if viewerUser == nil {
		return fmt.Errorf("the account isn't friends with %s", viewer)
	}

	message, err := json.Marshal(avatarUpdate{Type: "avatar_update", Avatar: backup.Avatar})
	if err != nil {
		return err
	}
	encrypted, err := publicKeyEncrypt(message, viewerUser.PublicKey, s.secretKey)
	if err != nil {
		return err
	}
	// The message is stored until the viewer's device retrieves it.
	body, err := json.Marshal(outboundMessage{CipherText: encrypted.CipherText, Nonce: encrypted.Nonce, Urgent: false, Transient: false})
	if err != nil {
		return err
	}
	return call("POST", "users/"+hex.EncodeToString(viewerUser.UserID)+"/messages", s.accessToken, body, "application/json", nil)
}

// sendLocation sends p's location to every friend the account shares with,
// and returns their usernames.
func sendLocation(p place, s *session, backup *snapshot, users map[string]snapshotUser) ([]string, error) {
	// The location_info message, in the app's format. The time is in
	// milliseconds.
	message, err := json.Marshal(locationInfo{
		Type:            "location_info",
		Latitude:        p.latitude,
		Longitude:       p.longitude,
		Time:            time.Now().UnixMilli(),
		Accuracy:        10,
		Movement:        "unknown",
		BatteryLevel:    100,
		BatteryCharging: false,
	})
	if err != nil {
		return nil, err
	}

	// Each friend's package goes into the drop box the account shares with
	// them, in one multipart request with a part per box.
	var body bytes.Buffer
	form := multipart.NewWriter(&body)
	var recipients []string
	for _, f := range backup.Friends {
		if f.SendingBoxID == nil {
			continue
		}
		user, ok := users[string(f.UserID)]
		if !ok {
			return nil, fmt.Errorf("the backup has a friend with no user entry")
		}
		pkg, err := publicKeyEncrypt(message, user.PublicKey, s.secretKey)
		if err != nil {
			return nil, fmt.Errorf("encrypting for %s: %w", user.Username, err)
		}
		pkgJSON, err := json.Marshal(pkg)
		if err != nil {
			return nil, err
		}
		header := textproto.MIMEHeader{}
		header.Set("Content-Disposition", fmt.Sprintf(`form-data; name="%s"`, hex.EncodeToString(f.SendingBoxID)))
		header.Set("Content-Type", "application/json")
		part, err := form.CreatePart(header)
		if err != nil {
			return nil, err
		}
		if _, err := part.Write(pkgJSON); err != nil {
			return nil, err
		}
		recipients = append(recipients, user.Username)
	}
	if err := form.Close(); err != nil {
		return nil, err
	}
	if len(recipients) == 0 {
		return nil, errors.New("the account shares its location with no one")
	}

	if err := call("POST", "drop-boxes/send", s.accessToken, body.Bytes(), form.FormDataContentType(), nil); err != nil {
		return nil, err
	}
	return recipients, nil
}

// A session holds what signing in returns, the access token and the
// account's keys.
type session struct {
	accessToken  string
	secretKey    []byte
	symmetricKey []byte
}

// logIn signs in to username with oscar's challenge and response. It
// decrypts the account's secret key with a key derived from password, and
// returns the challenge encrypted to the server's public key.
func logIn(username, password string) (*session, error) {
	var challenge authenticationChallenge
	if err := call("POST", "sessions/"+url.PathEscape(username)+"/challenge", "", nil, "", &challenge); err != nil {
		return nil, err
	}
	user := challenge.User
	if user.PasswordHashAlgorithm != "argon2id13" {
		return nil, fmt.Errorf("unsupported password hash algorithm %q", user.PasswordHashAlgorithm)
	}
	// libsodium's crypto_pwhash runs Argon2id with one lane and a memory
	// limit in bytes; argon2.IDKey takes it in KiB.
	passwordKey := argon2.IDKey([]byte(password), user.PasswordSalt, user.PasswordHashOperationsLimit,
		uint32(user.PasswordHashMemoryLimit/1024), 1, 32)

	secretKey, err := symmetricKeyDecrypt(user.WrappedSecretKey, user.WrappedSecretKeyNonce, passwordKey)
	if err != nil {
		return nil, errors.New("incorrect password")
	}

	var server struct {
		PublicKey []byte `json:"public_key"`
	}
	if err := call("GET", "public-key", "", nil, "", &server); err != nil {
		return nil, err
	}
	var finished struct {
		Challenge    encryptedData `json:"challenge"`
		CreationDate encryptedData `json:"creation_date"`
	}
	finished.Challenge, err = publicKeyEncrypt(challenge.Challenge, server.PublicKey, secretKey)
	if err != nil {
		return nil, err
	}
	finished.CreationDate, err = publicKeyEncrypt(challenge.CreationDate, server.PublicKey, secretKey)
	if err != nil {
		return nil, err
	}
	finishedJSON, err := json.Marshal(finished)
	if err != nil {
		return nil, err
	}

	var login loginResponse
	if err := call("POST", "sessions/"+url.PathEscape(username)+"/challenge-response", "", finishedJSON, "application/json", &login); err != nil {
		return nil, err
	}
	symmetricKey, err := symmetricKeyDecrypt(login.WrappedSymmetricKey, login.WrappedSymmetricKeyNonce, passwordKey)
	if err != nil {
		return nil, errors.New("couldn't decrypt the account's symmetric key")
	}
	return &session{accessToken: login.AccessToken, secretKey: secretKey, symmetricKey: symmetricKey}, nil
}

// backup returns the account's backup, which lists its friends and the
// drop boxes it shares its location through.
func (s *session) backup() (*snapshot, error) {
	var backup encryptedData
	if err := call("GET", "users/me/backup", s.accessToken, nil, "", &backup); err != nil {
		return nil, err
	}
	plain, err := symmetricKeyDecrypt(backup.CipherText, backup.Nonce, s.symmetricKey)
	if err != nil {
		return nil, errors.New("couldn't decrypt the backup")
	}
	var snap snapshot
	if err := json.Unmarshal(plain, &snap); err != nil {
		return nil, fmt.Errorf("reading the backup: %w", err)
	}
	return &snap, nil
}

// call sends a request to oscar and decodes the JSON response into result,
// unless result is nil. A response outside 2xx is returned as an error
// that includes oscar's error message.
func call(method, path, accessToken string, body []byte, contentType string, result any) error {
	req, err := http.NewRequest(method, apiURL+path, bytes.NewReader(body))
	if err != nil {
		return err
	}
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	if accessToken != "" {
		req.Header.Set("X-Oscar-Access-Token", accessToken)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return err
	}
	if resp.StatusCode < 200 || resp.StatusCode > 299 {
		return fmt.Errorf("%s %s: %s: %s", method, path, resp.Status, strings.TrimSpace(string(data)))
	}
	if result == nil {
		return nil
	}
	if err := json.Unmarshal(data, result); err != nil {
		return fmt.Errorf("%s %s: reading the response: %w", method, path, err)
	}
	return nil
}

// symmetricKeyDecrypt opens cipherText with libsodium's
// crypto_secretbox_easy format, which nacl/secretbox shares.
func symmetricKeyDecrypt(cipherText, nonce, key []byte) ([]byte, error) {
	if len(nonce) != 24 || len(key) != 32 {
		return nil, errors.New("invalid nonce or key length")
	}
	var n [24]byte
	var k [32]byte
	copy(n[:], nonce)
	copy(k[:], key)
	plain, ok := secretbox.Open(nil, cipherText, &n, &k)
	if !ok {
		return nil, errors.New("decryption failed")
	}
	return plain, nil
}

// publicKeyEncrypt encrypts message for receiverPublicKey with a random
// nonce, in libsodium's crypto_box_easy format, which nacl/box shares.
func publicKeyEncrypt(message, receiverPublicKey, senderSecretKey []byte) (encryptedData, error) {
	if len(receiverPublicKey) != 32 || len(senderSecretKey) != 32 {
		return encryptedData{}, errors.New("invalid key length")
	}
	var nonce [24]byte
	if _, err := rand.Read(nonce[:]); err != nil {
		return encryptedData{}, err
	}
	var receiver, sender [32]byte
	copy(receiver[:], receiverPublicKey)
	copy(sender[:], senderSecretKey)
	cipherText := box.Seal(nil, message, &nonce, &receiver, &sender)
	return encryptedData{CipherText: cipherText, Nonce: nonce[:]}, nil
}

// The types below are oscar's and the app's JSON formats. Go encodes
// []byte as standard base64, as they do.

type encryptedData struct {
	CipherText []byte `json:"cipher_text"`
	Nonce      []byte `json:"nonce"`
}

type authenticationChallenge struct {
	User struct {
		PublicKey                   []byte `json:"public_key"`
		WrappedSecretKey            []byte `json:"wrapped_secret_key"`
		WrappedSecretKeyNonce       []byte `json:"wrapped_secret_key_nonce"`
		PasswordSalt                []byte `json:"password_salt"`
		PasswordHashAlgorithm       string `json:"password_hash_algorithm"`
		PasswordHashOperationsLimit uint32 `json:"password_hash_operations_limit"`
		PasswordHashMemoryLimit     uint64 `json:"password_hash_memory_limit"`
	} `json:"user"`
	Challenge    []byte `json:"challenge"`
	CreationDate []byte `json:"creation_date"`
}

type loginResponse struct {
	ID                       []byte `json:"id"`
	AccessToken              string `json:"access_token"`
	WrappedSymmetricKey      []byte `json:"wrapped_symmetric_key"`
	WrappedSymmetricKeyNonce []byte `json:"wrapped_symmetric_key_nonce"`
}

// A snapshot is the part of the account's backup this command reads.
type snapshot struct {
	Friends []struct {
		UserID       []byte `json:"user_id"`
		SendingBoxID []byte `json:"sending_box_id"`
	} `json:"friends"`
	Users  []snapshotUser `json:"users"`
	Avatar []byte         `json:"avatar"`
}

type snapshotUser struct {
	UserID    []byte `json:"user_id"`
	PublicKey []byte `json:"public_key"`
	Username  string `json:"username"`
}

type outboundMessage struct {
	CipherText []byte `json:"cipher_text"`
	Nonce      []byte `json:"nonce"`
	Urgent     bool   `json:"urgent"`
	Transient  bool   `json:"transient"`
}

type avatarUpdate struct {
	Type   string `json:"type"`
	Avatar []byte `json:"avatar"`
}

type locationInfo struct {
	Type            string  `json:"type"`
	Latitude        float64 `json:"latitude"`
	Longitude       float64 `json:"longitude"`
	Time            int64   `json:"time"`
	Accuracy        float64 `json:"accuracy"`
	Movement        string  `json:"movement"`
	BatteryLevel    int     `json:"battery_level"`
	BatteryCharging bool    `json:"battery_charging"`
}
