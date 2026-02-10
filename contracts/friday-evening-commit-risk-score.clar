;; title: friday-evening-commit-risk-score
;; version: 1.0.0
;; summary: Predicts weekend-ruining pager alerts based on 4:47pm Friday deploys
;; description: This contract analyzes deployment timing patterns and historical incident data
;;              to calculate risk scores for deployments, with special focus on late Friday deployments.

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-invalid-input (err u202))
(define-constant err-unauthorized (err u203))
(define-constant err-already-exists (err u204))

;; Time window risk multipliers (basis points)
(define-constant risk-morning u100)           ;; 1x - Low risk (6am-12pm)
(define-constant risk-afternoon u150)         ;; 1.5x - Moderate risk (12pm-4pm)
(define-constant risk-late-afternoon u300)    ;; 3x - High risk (4pm-6pm)
(define-constant risk-evening u500)           ;; 5x - Very high risk (6pm-10pm)
(define-constant risk-night u800)             ;; 8x - Extreme risk (10pm-6am)

;; Day of week risk multipliers
(define-constant risk-monday u100)            ;; 1x baseline
(define-constant risk-tuesday u100)           ;; 1x baseline
(define-constant risk-wednesday u120)         ;; 1.2x slightly elevated
(define-constant risk-thursday u150)          ;; 1.5x elevated
(define-constant risk-friday u300)            ;; 3x high risk
(define-constant risk-saturday u500)          ;; 5x very high risk
(define-constant risk-sunday u400)            ;; 4x high risk

;; Incident severity scores
(define-constant severity-minor u100)
(define-constant severity-moderate u300)
(define-constant severity-major u600)
(define-constant severity-critical u1000)

;; Risk thresholds
(define-constant threshold-low u200)
(define-constant threshold-medium u500)
(define-constant threshold-high u1000)
(define-constant threshold-critical u2000)

;; Maximum values
(define-constant max-deployments u1000)
(define-constant max-incidents u500)

;; data vars
(define-data-var deployment-counter uint u0)
(define-data-var incident-counter uint u0)
(define-data-var total-risk-score uint u0)
(define-data-var authorized-deployers (list 20 principal) (list))

;; data maps
;; Records deployment events
(define-map deployments
  { deployment-id: uint }
  {
    deployer: principal,
    description: (string-ascii 128),
    timestamp: uint,
    day-of-week: uint,        ;; 0=Monday, 6=Sunday
    hour-of-day: uint,        ;; 0-23
    change-magnitude: uint,   ;; 1-10 scale
    had-incident: bool,
    incident-severity: (optional uint)
  }
)

;; Records incidents linked to deployments
(define-map incidents
  { incident-id: uint }
  {
    deployment-id: uint,
    severity: uint,
    time-to-incident: uint,   ;; blocks until incident
    resolution-time: uint,    ;; blocks to resolve
    description: (string-ascii 256)
  }
)

;; Historical risk patterns by time window
(define-map time-window-stats
  { hour: uint }
  {
    total-deployments: uint,
    total-incidents: uint,
    incident-rate: uint        ;; percentage * 100
  }
)

;; Historical risk patterns by day of week
(define-map day-of-week-stats
  { day: uint }
  {
    total-deployments: uint,
    total-incidents: uint,
    incident-rate: uint
  }
)

;; Deployer statistics
(define-map deployer-stats
  { deployer: principal }
  {
    total-deployments: uint,
    successful-deployments: uint,
    incident-count: uint,
    average-risk-score: uint
  }
)

;; Risk score cache
(define-map risk-scores
  { deployment-id: uint }
  {
    base-risk: uint,
    time-multiplier: uint,
    day-multiplier: uint,
    final-score: uint,
    risk-level: (string-ascii 16)
  }
)

;; public functions

;; Record a new deployment
(define-public (record-deployment 
    (description (string-ascii 128)) 
    (day-of-week uint) 
    (hour-of-day uint) 
    (change-magnitude uint))
  (let
    (
      (deployment-id (+ (var-get deployment-counter) u1))
    )
    (asserts! (is-authorized-deployer tx-sender) err-unauthorized)
    (asserts! (and (<= day-of-week u6) (<= hour-of-day u23) (and (>= change-magnitude u1) (<= change-magnitude u10))) err-invalid-input)
    
    ;; Create deployment record
    (map-set deployments
      { deployment-id: deployment-id }
      {
        deployer: tx-sender,
        description: description,
        timestamp: stacks-block-height,
        day-of-week: day-of-week,
        hour-of-day: hour-of-day,
        change-magnitude: change-magnitude,
        had-incident: false,
        incident-severity: none
      }
    )
    
    ;; Calculate and store risk score
    (let
      (
        (risk-data (calculate-deployment-risk day-of-week hour-of-day change-magnitude))
      )
      (map-set risk-scores
        { deployment-id: deployment-id }
        risk-data
      )
    )
    
    ;; Update statistics
    (update-time-window-stats hour-of-day false)
    (update-day-stats day-of-week false)
    (update-deployer-stats tx-sender false)
    
    ;; Increment counter
    (var-set deployment-counter deployment-id)
    
    (ok deployment-id)
  )
)

;; Record an incident related to a deployment
(define-public (record-incident 
    (deployment-id uint) 
    (severity uint) 
    (time-to-incident uint) 
    (resolution-time uint) 
    (description (string-ascii 256)))
  (let
    (
      (deployment (unwrap! (map-get? deployments { deployment-id: deployment-id }) err-not-found))
      (incident-id (+ (var-get incident-counter) u1))
    )
    (asserts! (is-authorized-deployer tx-sender) err-unauthorized)
    (asserts! (not (get had-incident deployment)) err-already-exists)
    (asserts! (and (>= severity u1) (<= severity u10)) err-invalid-input)
    
    ;; Create incident record
    (map-set incidents
      { incident-id: incident-id }
      {
        deployment-id: deployment-id,
        severity: severity,
        time-to-incident: time-to-incident,
        resolution-time: resolution-time,
        description: description
      }
    )
    
    ;; Update deployment record
    (map-set deployments
      { deployment-id: deployment-id }
      (merge deployment {
        had-incident: true,
        incident-severity: (some severity)
      })
    )
    
    ;; Update statistics
    (update-time-window-stats (get hour-of-day deployment) true)
    (update-day-stats (get day-of-week deployment) true)
    (update-deployer-stats (get deployer deployment) true)
    
    ;; Increment counter
    (var-set incident-counter incident-id)
    
    (ok incident-id)
  )
)

;; Add authorized deployer
(define-public (add-deployer (deployer principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set authorized-deployers 
      (unwrap-panic (as-max-len? 
        (append (var-get authorized-deployers) deployer) 
        u20
      ))
    )
    (ok true)
  )
)

;; Remove authorized deployer
(define-public (remove-deployer (deployer principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set authorized-deployers 
      (filter is-not-deployer (var-get authorized-deployers))
    )
    (ok true)
  )
)

;; read only functions

;; Get deployment details
(define-read-only (get-deployment (deployment-id uint))
  (map-get? deployments { deployment-id: deployment-id })
)

;; Get incident details
(define-read-only (get-incident (incident-id uint))
  (map-get? incidents { incident-id: incident-id })
)

;; Get risk score for deployment
(define-read-only (get-risk-score (deployment-id uint))
  (map-get? risk-scores { deployment-id: deployment-id })
)

;; Get time window statistics
(define-read-only (get-time-window-stats (hour uint))
  (map-get? time-window-stats { hour: hour })
)

;; Get day of week statistics
(define-read-only (get-day-stats (day uint))
  (map-get? day-of-week-stats { day: day })
)

;; Get deployer statistics
(define-read-only (get-deployer-stats (deployer principal))
  (map-get? deployer-stats { deployer: deployer })
)

;; Calculate risk for proposed deployment
(define-read-only (calculate-risk (day-of-week uint) (hour-of-day uint) (change-magnitude uint))
  (ok (calculate-deployment-risk day-of-week hour-of-day change-magnitude))
)

;; Get total deployments
(define-read-only (get-total-deployments)
  (ok (var-get deployment-counter))
)

;; Get total incidents
(define-read-only (get-total-incidents)
  (ok (var-get incident-counter))
)

;; Check if principal is authorized deployer
(define-read-only (is-authorized-deployer (deployer principal))
  (or 
    (is-eq deployer contract-owner)
    (is-some (index-of (var-get authorized-deployers) deployer))
  )
)

;; Get risk level description
(define-read-only (get-risk-level (score uint))
  (if (< score threshold-low)
    (ok "LOW")
    (if (< score threshold-medium)
      (ok "MEDIUM")
      (if (< score threshold-high)
        (ok "HIGH")
        (ok "CRITICAL")
      )
    )
  )
)

;; private functions

;; Calculate deployment risk score
(define-private (calculate-deployment-risk (day-of-week uint) (hour-of-day uint) (change-magnitude uint))
  (let
    (
      (time-multiplier (get-time-multiplier hour-of-day))
      (day-multiplier (get-day-multiplier day-of-week))
      (base-risk (* change-magnitude u100))
      (time-adjusted (/ (* base-risk time-multiplier) u100))
      (final-score (/ (* time-adjusted day-multiplier) u100))
      (risk-level (unwrap-panic (get-risk-level final-score)))
    )
    {
      base-risk: base-risk,
      time-multiplier: time-multiplier,
      day-multiplier: day-multiplier,
      final-score: final-score,
      risk-level: risk-level
    }
  )
)

;; Get time-based risk multiplier
(define-private (get-time-multiplier (hour uint))
  (if (and (>= hour u6) (< hour u12))
    risk-morning
    (if (and (>= hour u12) (< hour u16))
      risk-afternoon
      (if (and (>= hour u16) (< hour u18))
        risk-late-afternoon
        (if (and (>= hour u18) (< hour u22))
          risk-evening
          risk-night
        )
      )
    )
  )
)

;; Get day-based risk multiplier
(define-private (get-day-multiplier (day uint))
  (if (is-eq day u0)
    risk-monday
    (if (is-eq day u1)
      risk-tuesday
      (if (is-eq day u2)
        risk-wednesday
        (if (is-eq day u3)
          risk-thursday
          (if (is-eq day u4)
            risk-friday
            (if (is-eq day u5)
              risk-saturday
              risk-sunday
            )
          )
        )
      )
    )
  )
)

;; Update time window statistics
(define-private (update-time-window-stats (hour uint) (had-incident bool))
  (match (map-get? time-window-stats { hour: hour })
    existing-stats
      (let
        (
          (new-deployments (+ (get total-deployments existing-stats) u1))
          (new-incidents (+ (get total-incidents existing-stats) (if had-incident u1 u0)))
          (new-rate (/ (* new-incidents u10000) new-deployments))
        )
        (map-set time-window-stats
          { hour: hour }
          {
            total-deployments: new-deployments,
            total-incidents: new-incidents,
            incident-rate: new-rate
          }
        )
      )
    (map-set time-window-stats
      { hour: hour }
      {
        total-deployments: u1,
        total-incidents: (if had-incident u1 u0),
        incident-rate: (if had-incident u10000 u0)
      }
    )
  )
)

;; Update day of week statistics
(define-private (update-day-stats (day uint) (had-incident bool))
  (match (map-get? day-of-week-stats { day: day })
    existing-stats
      (let
        (
          (new-deployments (+ (get total-deployments existing-stats) u1))
          (new-incidents (+ (get total-incidents existing-stats) (if had-incident u1 u0)))
          (new-rate (/ (* new-incidents u10000) new-deployments))
        )
        (map-set day-of-week-stats
          { day: day }
          {
            total-deployments: new-deployments,
            total-incidents: new-incidents,
            incident-rate: new-rate
          }
        )
      )
    (map-set day-of-week-stats
      { day: day }
      {
        total-deployments: u1,
        total-incidents: (if had-incident u1 u0),
        incident-rate: (if had-incident u10000 u0)
      }
    )
  )
)

;; Update deployer statistics
(define-private (update-deployer-stats (deployer principal) (had-incident bool))
  (match (map-get? deployer-stats { deployer: deployer })
    existing-stats
      (let
        (
          (new-total (+ (get total-deployments existing-stats) u1))
          (new-successful (+ (get successful-deployments existing-stats) (if had-incident u0 u1)))
          (new-incidents (+ (get incident-count existing-stats) (if had-incident u1 u0)))
        )
        (map-set deployer-stats
          { deployer: deployer }
          {
            total-deployments: new-total,
            successful-deployments: new-successful,
            incident-count: new-incidents,
            average-risk-score: (get average-risk-score existing-stats)
          }
        )
      )
    (map-set deployer-stats
      { deployer: deployer }
      {
        total-deployments: u1,
        successful-deployments: (if had-incident u0 u1),
        incident-count: (if had-incident u1 u0),
        average-risk-score: u0
      }
    )
  )
)

;; Filter helper for removing deployer
(define-private (is-not-deployer (deployer principal))
  (not (is-eq deployer tx-sender))
)


