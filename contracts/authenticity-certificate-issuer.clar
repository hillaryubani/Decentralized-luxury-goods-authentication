;; authenticity-certificate-issuer
;; Issues certificates at point of sale, tracks ownership transfers, verifies authenticity on resale, and prevents duplicates

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-transfer (err u104))
(define-constant err-not-authorized-brand (err u105))
(define-constant err-certificate-revoked (err u106))
(define-constant err-duplicate-serial (err u107))
(define-constant err-invalid-data (err u108))

;; Data Variables
(define-data-var certificate-nonce uint u0)
(define-data-var brand-nonce uint u0)
(define-data-var total-certificates-issued uint u0)
(define-data-var total-transfers uint u0)

;; Data Maps
(define-map brands
  uint
  {
    name: (string-ascii 100),
    admin: principal,
    authorized-issuers: (list 20 principal),
    total-certificates: uint,
    registered-at: uint,
    is-active: bool
  }
)

(define-map brand-lookup
  principal
  uint
)

(define-map certificates
  uint
  {
    serial-number: (string-ascii 100),
    product-name: (string-ascii 200),
    brand-id: uint,
    issuer: principal,
    current-owner: principal,
    purchase-price: uint,
    issue-date: uint,
    certificate-hash: (buff 32),
    is-authentic: bool,
    is-revoked: bool,
    transfer-count: uint
  }
)

(define-map serial-number-lookup
  { brand-id: uint, serial-number: (string-ascii 100) }
  uint
)

(define-map ownership-history
  { certificate-id: uint, index: uint }
  {
    owner: principal,
    transferred-at: uint,
    transfer-price: (optional uint)
  }
)

(define-map owner-certificates
  { owner: principal, index: uint }
  uint
)

(define-map owner-certificate-count
  principal
  uint
)

(define-map verification-requests
  uint
  {
    certificate-id: uint,
    verifier: principal,
    verified-at: uint,
    is-authentic: bool
  }
)

;; Private Functions
(define-private (is-brand-admin (brand-id uint) (caller principal))
  (match (map-get? brands brand-id)
    brand (is-eq (get admin brand) caller)
    false
  )
)

(define-private (is-authorized-issuer (brand-id uint) (caller principal))
  (match (map-get? brands brand-id)
    brand 
    (or 
      (is-eq (get admin brand) caller)
      (is-some (index-of (get authorized-issuers brand) caller))
    )
    false
  )
)

(define-private (get-brand-id (caller principal))
  (map-get? brand-lookup caller)
)

(define-private (generate-certificate-hash 
  (serial-number (string-ascii 100)) 
  (brand-id uint) 
  (issue-date uint)
)
  (sha256 (concat 
    (concat (unwrap-panic (to-consensus-buff? serial-number)) (unwrap-panic (to-consensus-buff? brand-id)))
    (unwrap-panic (to-consensus-buff? issue-date))
  ))
)

;; Read-only Functions
(define-read-only (get-brand (brand-id uint))
  (map-get? brands brand-id)
)

(define-read-only (get-brand-by-admin (admin principal))
  (match (map-get? brand-lookup admin)
    brand-id (map-get? brands brand-id)
    none
  )
)

(define-read-only (get-certificate (certificate-id uint))
  (map-get? certificates certificate-id)
)

(define-read-only (get-certificate-by-serial (brand-id uint) (serial-number (string-ascii 100)))
  (match (map-get? serial-number-lookup { brand-id: brand-id, serial-number: serial-number })
    certificate-id (map-get? certificates certificate-id)
    none
  )
)

(define-read-only (get-ownership-history (certificate-id uint) (index uint))
  (map-get? ownership-history { certificate-id: certificate-id, index: index })
)

(define-read-only (get-owner-certificate-count (owner principal))
  (default-to u0 (map-get? owner-certificate-count owner))
)

(define-read-only (get-owner-certificate-at-index (owner principal) (index uint))
  (map-get? owner-certificates { owner: owner, index: index })
)

(define-read-only (get-total-certificates-issued)
  (var-get total-certificates-issued)
)

(define-read-only (get-total-transfers)
  (var-get total-transfers)
)

(define-read-only (verify-certificate-authenticity (certificate-id uint))
  (match (map-get? certificates certificate-id)
    cert
    (ok {
      is-authentic: (get is-authentic cert),
      is-revoked: (get is-revoked cert),
      current-owner: (get current-owner cert),
      brand-id: (get brand-id cert),
      transfer-count: (get transfer-count cert)
    })
    err-not-found
  )
)

;; Public Functions
(define-public (register-brand 
  (name (string-ascii 100))
  (authorized-issuers (list 20 principal))
)
  (let
    (
      (brand-id (+ (var-get brand-nonce) u1))
      (admin tx-sender)
    )
    ;; Check if brand already registered
    (asserts! (is-none (map-get? brand-lookup admin)) err-already-exists)
    
    ;; Register brand
    (map-set brands brand-id {
      name: name,
      admin: admin,
      authorized-issuers: authorized-issuers,
      total-certificates: u0,
      registered-at: stacks-block-height,
      is-active: true
    })
    
    ;; Create lookup entry
    (map-set brand-lookup admin brand-id)
    
    ;; Update nonce
    (var-set brand-nonce brand-id)
    
    (ok brand-id)
  )
)

(define-public (issue-certificate
  (serial-number (string-ascii 100))
  (product-name (string-ascii 200))
  (brand-id uint)
  (purchase-price uint)
  (customer principal)
)
  (let
    (
      (brand (unwrap! (map-get? brands brand-id) err-not-found))
      (certificate-id (+ (var-get certificate-nonce) u1))
      (cert-hash (generate-certificate-hash serial-number brand-id stacks-block-height))
    )
    ;; Validate issuer is authorized
    (asserts! (is-authorized-issuer brand-id tx-sender) err-not-authorized-brand)
    
    ;; Validate brand is active
    (asserts! (get is-active brand) err-unauthorized)
    
    ;; Check serial number doesn't already exist
    (asserts! (is-none (map-get? serial-number-lookup { brand-id: brand-id, serial-number: serial-number })) 
              err-duplicate-serial)
    
    ;; Create certificate
    (map-set certificates certificate-id {
      serial-number: serial-number,
      product-name: product-name,
      brand-id: brand-id,
      issuer: tx-sender,
      current-owner: customer,
      purchase-price: purchase-price,
      issue-date: stacks-block-height,
      certificate-hash: cert-hash,
      is-authentic: true,
      is-revoked: false,
      transfer-count: u0
    })
    
    ;; Create serial number lookup
    (map-set serial-number-lookup
      { brand-id: brand-id, serial-number: serial-number }
      certificate-id
    )
    
    ;; Record initial ownership
    (map-set ownership-history
      { certificate-id: certificate-id, index: u0 }
      {
        owner: customer,
        transferred-at: stacks-block-height,
        transfer-price: (some purchase-price)
      }
    )
    
    ;; Add to owner's certificate list
    (let
      (
        (owner-count (default-to u0 (map-get? owner-certificate-count customer)))
      )
      (map-set owner-certificates
        { owner: customer, index: owner-count }
        certificate-id
      )
      (map-set owner-certificate-count customer (+ owner-count u1))
    )
    
    ;; Update brand statistics
    (map-set brands brand-id
      (merge brand { total-certificates: (+ (get total-certificates brand) u1) })
    )
    
    ;; Update global statistics
    (var-set certificate-nonce certificate-id)
    (var-set total-certificates-issued (+ (var-get total-certificates-issued) u1))
    
    (ok certificate-id)
  )
)

(define-public (transfer-ownership
  (certificate-id uint)
  (new-owner principal)
  (sale-price (optional uint))
)
  (let
    (
      (cert (unwrap! (map-get? certificates certificate-id) err-not-found))
      (current-transfer-count (get transfer-count cert))
      (new-transfer-count (+ current-transfer-count u1))
    )
    ;; Validate caller is current owner
    (asserts! (is-eq tx-sender (get current-owner cert)) err-unauthorized)
    
    ;; Validate certificate is not revoked
    (asserts! (not (get is-revoked cert)) err-certificate-revoked)
    
    ;; Update certificate ownership
    (map-set certificates certificate-id
      (merge cert {
        current-owner: new-owner,
        transfer-count: new-transfer-count
      })
    )
    
    ;; Record ownership transfer
    (map-set ownership-history
      { certificate-id: certificate-id, index: new-transfer-count }
      {
        owner: new-owner,
        transferred-at: stacks-block-height,
        transfer-price: sale-price
      }
    )
    
    ;; Add to new owner's certificate list
    (let
      (
        (owner-count (default-to u0 (map-get? owner-certificate-count new-owner)))
      )
      (map-set owner-certificates
        { owner: new-owner, index: owner-count }
        certificate-id
      )
      (map-set owner-certificate-count new-owner (+ owner-count u1))
    )
    
    ;; Update global transfer count
    (var-set total-transfers (+ (var-get total-transfers) u1))
    
    (ok true)
  )
)

(define-public (revoke-certificate (certificate-id uint))
  (let
    (
      (cert (unwrap! (map-get? certificates certificate-id) err-not-found))
      (brand-id (get brand-id cert))
    )
    ;; Only brand admin can revoke
    (asserts! (is-brand-admin brand-id tx-sender) err-unauthorized)
    
    ;; Revoke certificate
    (map-set certificates certificate-id
      (merge cert { is-revoked: true })
    )
    
    (ok true)
  )
)

(define-public (add-authorized-issuer (brand-id uint) (new-issuer principal))
  (let
    (
      (brand (unwrap! (map-get? brands brand-id) err-not-found))
      (current-issuers (get authorized-issuers brand))
    )
    ;; Only brand admin can add issuers
    (asserts! (is-brand-admin brand-id tx-sender) err-unauthorized)
    
    ;; Check if issuer already exists
    (asserts! (is-none (index-of current-issuers new-issuer)) err-already-exists)
    
    ;; Add new issuer
    (match (as-max-len? (append current-issuers new-issuer) u20)
      new-list
      (begin
        (map-set brands brand-id
          (merge brand { authorized-issuers: new-list })
        )
        (ok true)
      )
      err-invalid-data
    )
  )
)

(define-public (deactivate-brand (brand-id uint))
  (let
    (
      (brand (unwrap! (map-get? brands brand-id) err-not-found))
    )
    ;; Only brand admin can deactivate
    (asserts! (is-brand-admin brand-id tx-sender) err-unauthorized)
    
    (map-set brands brand-id
      (merge brand { is-active: false })
    )
    
    (ok true)
  )
)

(define-public (verify-and-log (certificate-id uint))
  (let
    (
      (cert (unwrap! (map-get? certificates certificate-id) err-not-found))
    )
    ;; Anyone can verify, but we log the verification
    (map-set verification-requests certificate-id {
      certificate-id: certificate-id,
      verifier: tx-sender,
      verified-at: stacks-block-height,
      is-authentic: (and (get is-authentic cert) (not (get is-revoked cert)))
    })
    
    (ok {
      is-authentic: (get is-authentic cert),
      is-revoked: (get is-revoked cert),
      brand-id: (get brand-id cert),
      current-owner: (get current-owner cert)
    })
  )
)

;; title: authenticity-certificate-issuer
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

