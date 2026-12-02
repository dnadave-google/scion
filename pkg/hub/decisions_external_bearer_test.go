//go:build !no_sqlite

// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

package hub

import (
	"bytes"
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/GoogleCloudPlatform/scion/pkg/hub/authzop"
	"github.com/GoogleCloudPlatform/scion/pkg/store"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// TestDecisionAnswer_ExternalBearerAndUAT verifies the credential contract of
// POST /api/v1/decisions/{rowId}/answer:
//   - A user access token (PAT / CredentialKindUAT) is rejected with HTTP 403
//     and details.credential="session_required" (reason INTERACTIVE_STATE), and
//     records no answer.
//   - A Google OIDC bearer token passed through via AuthTypeExternalBearer
//     (hubBearer) authenticates as CredentialKindInteractive and succeeds with
//     surface="native", recording the answer and delivering the response.
func TestDecisionAnswer_ExternalBearerAndUAT(t *testing.T) {
	f := newDecisionsFixture(t)
	_, res := f.topicPrompt(t, oneDecision, false)
	rowID := res.Decisions[0].RowID

	t.Run("rejects_UAT_with_403_session_required", func(t *testing.T) {
		uat := NewScopedUserIdentity(authUser(f.bob), f.project.ID, []string{"project:read", "inbox:write"})
		require.Equal(t, CredentialKindUAT, credentialContextForIdentity(uat).Kind)

		rec := requestAsIdentity(t, f.srv, uat, http.MethodPost, "/api/v1/decisions/"+rowID+"/answer", map[string]interface{}{
			"choice_id": "1",
			"surface":   store.DecisionSurfaceNative,
		})
		require.Equal(t, http.StatusForbidden, rec.Code, "body: %s", rec.Body.String())

		_, details := errorCodeAndDetails(t, rec)
		assert.Equal(t, "session_required", details["credential"])
		assert.Equal(t, string(authzop.ReasonInteractiveState), details["reason"])

		d, err := f.store.GetDecision(context.Background(), rowID)
		require.NoError(t, err)
		assert.Empty(t, d.Answers, "rejected UAT must not record an answer")
	})

	t.Run("accepts_ExternalBearer_hubBearer_OIDC_with_native_surface", func(t *testing.T) {
		kp := newGCVTestKeyPair("decisions-ext-bearer-kid-1")
		endpoints := newTestEndpoints(
			http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "application/json")
				_, _ = w.Write(gcvJWKSJSON(kp))
			}),
			http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				t.Error("tokeninfo must not be called for a Google OIDC ID token")
			}),
			http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				t.Error("userinfo must not be called for a Google OIDC ID token")
			}),
		)
		defer endpoints.close()

		// Bind bob's existing Hub user record to a Google external identity sub
		// so NewGoogleIdentityResolver resolves the OIDC ID token to f.bob.
		const bobGoogleSub = "google-sub-bob-decisions-test"
		extStore := newMemExtIDStore()
		require.NoError(t, extStore.CreateExternalIdentity(context.Background(), &ExternalIdentityBinding{
			ID:       "binding-bob-decisions",
			UserID:   f.bob.ID,
			Provider: "google",
			Issuer:   googleCanonicalIssuer,
			Subject:  bobGoogleSub,
			Email:    f.bob.Email,
		}))

		resolver := NewGoogleIdentityResolver(f.store, extStore, alwaysAuthorized, nil, slog.Default())
		authCfg := newExternalBearerConfig(t, newTestValidator(endpoints), resolver)

		claims := validIDTokenClaims()
		claims["sub"] = bobGoogleSub
		claims["email"] = f.bob.Email
		claims["aud"] = externalBearerTestAudience
		idToken := signIDToken(kp, claims)

		var seenAuthType string
		var seenCredKind CredentialKind
		handler := UnifiedAuthMiddleware(authCfg)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			seenAuthType = requestAuthType(r.Context())
			seenCredKind = GetCredentialContextFromContext(r.Context()).Kind
			f.srv.handleDecisionRoutes(w, r)
		}))

		body, err := json.Marshal(map[string]interface{}{
			"choice_id": "1",
			"surface":   store.DecisionSurfaceNative,
		})
		require.NoError(t, err)

		req := httptest.NewRequest(http.MethodPost, "/api/v1/decisions/"+rowID+"/answer", bytes.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+idToken)
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)

		require.Equal(t, http.StatusOK, rec.Code, "body: %s", rec.Body.String())
		assert.Equal(t, AuthTypeExternalBearer, seenAuthType)
		assert.Equal(t, CredentialKindInteractive, seenCredKind)

		var resp DecisionAnswerResponse
		require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
		assert.Equal(t, store.DecisionStatusDecided, resp.Decision.Status)
		require.NotNil(t, resp.Decision.Decision)
		assert.Equal(t, "1", resp.Decision.Decision.ChoiceID)
		assert.Equal(t, store.DecisionSurfaceNative, resp.Decision.Decision.Surface)
		assert.Equal(t, f.bob.ID, resp.Decision.Decision.AnsweredByUserID)
		assert.NotEmpty(t, resp.ResponseMessageID)
	})
}
