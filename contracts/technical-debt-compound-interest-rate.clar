;; title: technical-debt-compound-interest-rate
;; version: 1.0.0
;; summary: Calculates exponential growth of temporary workarounds into load-bearing nightmares
;; description: This contract tracks technical debt accumulation using compound interest models,
;;              measuring how quick fixes and workarounds compound into critical infrastructure over time.

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-severity (err u103))
(define-constant err-invalid-timestamp (err u104))
(define-constant err-unauthorized (err u105))

;; Severity levels for workarounds (1-10 scale)
(define-constant severity-trivial u1)
(define-constant severity-minor u3)
(define-constant severity-moderate u5)
(define-constant severity-major u7)
(define-constant severity-critical u10)

;; Base interest rates (per month in basis points)
(define-constant base-rate-trivial u50)      ;; 0.5% per month
(define-constant base-rate-minor u100)       ;; 1% per month
(define-constant base-rate-moderate u200)    ;; 2% per month
(define-constant base-rate-major u400)       ;; 4% per month
(define-constant base-rate-critical u800)    ;; 8% per month

;; Time constants (in blocks, ~10 min per block)
(define-constant blocks-per-month u4320)     ;; ~30 days
(define-constant max-age-multiplier u1000)   ;; 10x multiplier cap

;; data vars
(define-data-var workaround-counter uint u0)
(define-data-var total-debt-score uint u0)
(define-data-var authorized-contributors (list 10 principal) (list))

;; data maps
;; Stores workaround details
(define-map workarounds
  { workaround-id: uint }
  {
    author: principal,
    description: (string-ascii 256),
    severity: uint,
    created-at: uint,
    dependencies: (list 5 uint),
    is-resolved: bool,
    resolved-at: (optional uint)
  }
)

;; Tracks workaround impact scores over time
(define-map debt-scores
  { workaround-id: uint }
  {
    base-score: uint,
    current-score: uint,
    last-calculated: uint,
    age-multiplier: uint
  }
)

;; Tracks dependencies between workarounds
(define-map dependency-graph
  { parent-id: uint, child-id: uint }
  { relationship: (string-ascii 64) }
)

;; Author statistics
(define-map author-stats
  { author: principal }
  {
    total-workarounds: uint,
    resolved-count: uint,
    total-debt-contributed: uint
  }
)

;; public functions

;; Add a new workaround to track
(define-public (record-workaround (description (string-ascii 256)) (severity uint) (dependencies (list 5 uint)))
  (let
    (
      (workaround-id (+ (var-get workaround-counter) u1))
    )
    (asserts! (is-authorized-contributor tx-sender) err-unauthorized)
    (asserts! (and (>= severity u1) (<= severity u10)) err-invalid-severity)
    
    ;; Create workaround record
    (map-set workarounds
      { workaround-id: workaround-id }
      {
        author: tx-sender,
        description: description,
        severity: severity,
        created-at: stacks-block-height,
        dependencies: dependencies,
        is-resolved: false,
        resolved-at: none
      }
    )
    
    ;; Initialize debt score
    (let
      ((base-score (calculate-base-score severity)))
      (map-set debt-scores
        { workaround-id: workaround-id }
        {
          base-score: base-score,
          current-score: base-score,
          last-calculated: stacks-block-height,
          age-multiplier: u100
        }
      )
    )
    
    ;; Update author stats
    (update-author-stats tx-sender u1 false)
    
    ;; Increment counter
    (var-set workaround-counter workaround-id)
    
    (ok workaround-id)
  )
)

;; Mark a workaround as resolved
(define-public (resolve-workaround (workaround-id uint))
  (let
    (
      (workaround (unwrap! (map-get? workarounds { workaround-id: workaround-id }) err-not-found))
    )
    (asserts! (is-owner-or-author workaround-id tx-sender) err-unauthorized)
    (asserts! (not (get is-resolved workaround)) err-already-exists)
    
    ;; Update workaround status
    (map-set workarounds
      { workaround-id: workaround-id }
      (merge workaround {
        is-resolved: true,
        resolved-at: (some stacks-block-height)
      })
    )
    
    ;; Update author stats
    (update-author-stats (get author workaround) u0 true)
    
    (ok true)
  )
)

;; Add contributor authorization
(define-public (add-contributor (contributor principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set authorized-contributors 
      (unwrap-panic (as-max-len? 
        (append (var-get authorized-contributors) contributor) 
        u10
      ))
    )
    (ok true)
  )
)

;; Remove contributor authorization
(define-public (remove-contributor (contributor principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set authorized-contributors 
      (filter is-not-contributor (var-get authorized-contributors))
    )
    (ok true)
  )
)

;; Update debt score for a workaround
(define-public (update-debt-score (workaround-id uint))
  (let
    (
      (workaround (unwrap! (map-get? workarounds { workaround-id: workaround-id }) err-not-found))
      (debt-score (unwrap! (map-get? debt-scores { workaround-id: workaround-id }) err-not-found))
    )
    (asserts! (not (get is-resolved workaround)) err-not-found)
    
    (let
      (
        (age (- stacks-block-height (get created-at workaround)))
        (months-old (/ age blocks-per-month))
        (new-multiplier (calculate-age-multiplier months-old))
        (new-score (calculate-compound-score (get base-score debt-score) new-multiplier))
      )
      (map-set debt-scores
        { workaround-id: workaround-id }
        (merge debt-score {
          current-score: new-score,
          last-calculated: stacks-block-height,
          age-multiplier: new-multiplier
        })
      )
      (ok new-score)
    )
  )
)

;; read only functions

;; Get workaround details
(define-read-only (get-workaround (workaround-id uint))
  (map-get? workarounds { workaround-id: workaround-id })
)

;; Get current debt score
(define-read-only (get-debt-score (workaround-id uint))
  (map-get? debt-scores { workaround-id: workaround-id })
)

;; Calculate current debt score with fresh calculation
(define-read-only (calculate-current-debt (workaround-id uint))
  (match (map-get? workarounds { workaround-id: workaround-id })
    workaround
      (match (map-get? debt-scores { workaround-id: workaround-id })
        debt-score
          (if (get is-resolved workaround)
            (ok u0)
            (let
              (
                (age (- stacks-block-height (get created-at workaround)))
                (months-old (/ age blocks-per-month))
                (multiplier (calculate-age-multiplier months-old))
                (score (calculate-compound-score (get base-score debt-score) multiplier))
              )
              (ok score)
            )
          )
        err-not-found
      )
    err-not-found
  )
)

;; Get author statistics
(define-read-only (get-author-stats (author principal))
  (map-get? author-stats { author: author })
)

;; Get total workarounds count
(define-read-only (get-total-workarounds)
  (ok (var-get workaround-counter))
)

;; Get total debt score
(define-read-only (get-total-debt-score)
  (ok (var-get total-debt-score))
)

;; Check if principal is authorized
(define-read-only (is-authorized-contributor (contributor principal))
  (or 
    (is-eq contributor contract-owner)
    (is-some (index-of (var-get authorized-contributors) contributor))
  )
)

;; private functions

;; Calculate base score from severity
(define-private (calculate-base-score (severity uint))
  (if (<= severity u2)
    (* severity base-rate-trivial)
    (if (<= severity u4)
      (* severity base-rate-minor)
      (if (<= severity u6)
        (* severity base-rate-moderate)
        (if (<= severity u8)
          (* severity base-rate-major)
          (* severity base-rate-critical)
        )
      )
    )
  )
)

;; Calculate age multiplier with exponential growth
(define-private (calculate-age-multiplier (months uint))
  (let
    (
      ;; Exponential growth: multiplier = 100 * (1.1 ^ months)
      (multiplier (+ u100 (* months u10)))
    )
    (if (> multiplier max-age-multiplier)
      max-age-multiplier
      multiplier
    )
  )
)

;; Calculate compound score
(define-private (calculate-compound-score (base-score uint) (multiplier uint))
  (/ (* base-score multiplier) u100)
)

;; Update author statistics
(define-private (update-author-stats (author principal) (new-workaround uint) (is-resolution bool))
  (match (map-get? author-stats { author: author })
    existing-stats
      (map-set author-stats
        { author: author }
        {
          total-workarounds: (+ (get total-workarounds existing-stats) new-workaround),
          resolved-count: (+ (get resolved-count existing-stats) (if is-resolution u1 u0)),
          total-debt-contributed: (get total-debt-contributed existing-stats)
        }
      )
    (map-set author-stats
      { author: author }
      {
        total-workarounds: new-workaround,
        resolved-count: (if is-resolution u1 u0),
        total-debt-contributed: u0
      }
    )
  )
)

;; Check if caller is owner or author of workaround
(define-private (is-owner-or-author (workaround-id uint) (caller principal))
  (match (map-get? workarounds { workaround-id: workaround-id })
    workaround
      (or 
        (is-eq caller contract-owner)
        (is-eq caller (get author workaround))
      )
    false
  )
)

;; Filter helper for removing contributor
(define-private (is-not-contributor (contributor principal))
  (not (is-eq contributor tx-sender))
)


