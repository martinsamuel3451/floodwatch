;; Floodwatch Inspection Tracker - Community Drainage Monitoring System
;; Manages drainage inspection reports and community participation

;; ================================
;; CONSTANTS & ERROR CODES
;; ================================

(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-input (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-invalid-status (err u105))
(define-constant err-location-limit (err u106))
(define-constant err-duplicate-report (err u107))
(define-constant err-insufficient-stake (err u108))
(define-constant err-validation-closed (err u109))

;; Drainage condition levels
(define-constant condition-excellent u5)
(define-constant condition-good u4)
(define-constant condition-fair u3)
(define-constant condition-poor u2)
(define-constant condition-critical u1)

;; Inspection statuses
(define-constant status-pending u1)
(define-constant status-validated u2)
(define-constant status-disputed u3)
(define-constant status-resolved u4)
(define-constant status-archived u5)

;; Inspector verification levels
(define-constant level-community u1)
(define-constant level-verified u2)
(define-constant level-expert u3)
(define-constant level-authority u4)

;; Location constants
(define-constant max-inspections-per-location u50)
(define-constant validation-window u1440) ;; ~10 days in blocks
(define-constant location-radius u100) ;; meters for duplicate detection

;; ================================
;; DATA STRUCTURES
;; ================================

;; Community inspector profiles
(define-map inspectors
  principal
  {
    name: (string-ascii 100),
    verification-level: uint,
    total-inspections: uint,
    accuracy-score: uint,
    reputation-points: uint,
    joined-at: uint,
    active: bool,
    specialization: (string-ascii 50)
  }
)

;; Drainage inspection reports
(define-map inspections
  uint
  {
    inspector: principal,
    location-lat: int,
    location-lng: int,
    condition-level: uint,
    urgency-score: uint,
    description: (string-ascii 500),
    evidence-hash: (string-ascii 64),
    weather-conditions: (string-ascii 100),
    submitted-at: uint,
    status: uint,
    validation-count: uint,
    dispute-count: uint,
    resolved-at: (optional uint),
    municipal-response: (optional (string-ascii 300))
  }
)

;; Location tracking for area coverage
(define-map location-coverage
  {lat: int, lng: int}
  {
    total-inspections: uint,
    latest-inspection: uint,
    average-condition: uint,
    critical-alerts: uint,
    coverage-score: uint
  }
)

;; Community validation of reports
(define-map validations
  {inspection-id: uint, validator: principal}
  {
    validation-score: uint,
    confidence-level: uint,
    feedback: (string-ascii 200),
    submitted-at: uint,
    stake-amount: uint
  }
)

;; Area alerts and notifications
(define-map area-alerts
  uint
  {
    location-lat: int,
    location-lng: int,
    alert-type: (string-ascii 50),
    severity-level: uint,
    description: (string-ascii 300),
    created-at: uint,
    expires-at: uint,
    confirmed: bool,
    affected-area: uint
  }
)

;; Municipal responses and actions
(define-map municipal-actions
  uint
  {
    inspection-id: uint,
    authority: principal,
    action-type: (string-ascii 100),
    description: (string-ascii 400),
    scheduled-date: uint,
    completion-date: (optional uint),
    budget-allocated: uint,
    status: uint
  }
)

;; System statistics and metrics
(define-map system-metrics
  (string-ascii 30)
  uint
)

;; ================================
;; DATA VARIABLES
;; ================================

(define-data-var next-inspection-id uint u1)
(define-data-var next-alert-id uint u1)
(define-data-var next-action-id uint u1)
(define-data-var total-inspectors uint u0)
(define-data-var system-active bool true)
(define-data-var validation-required-stake uint u1000) ;; minimum stake for validation
(define-data-var community-fund uint u0)

;; ================================
;; PRIVATE FUNCTIONS
;; ================================

;; Calculate distance between two GPS coordinates (simplified)
(define-private (calculate-distance (lat1 int) (lng1 int) (lat2 int) (lng2 int))
  (let (
    (lat-diff (if (> lat1 lat2) (- lat1 lat2) (- lat2 lat1)))
    (lng-diff (if (> lng1 lng2) (- lng1 lng2) (- lng2 lng1)))
  )
    (+ lat-diff lng-diff) ;; Simplified distance calculation
  )
)

;; Check if location has recent inspection (within 24 hours)
(define-private (has-recent-inspection (lat int) (lng int))
  (let ((recent-threshold (- stacks-block-height u144))) ;; ~24 hours
    (match (map-get? location-coverage {lat: lat, lng: lng})
      location-data (> (get latest-inspection location-data) recent-threshold)
      false
    )
  )
)

;; Update location coverage statistics
(define-private (update-location-coverage (lat int) (lng int) (condition uint))
  (let (
    (current-data (default-to 
      {total-inspections: u0, latest-inspection: u0, average-condition: u3, critical-alerts: u0, coverage-score: u0}
      (map-get? location-coverage {lat: lat, lng: lng})
    ))
    (new-total (+ (get total-inspections current-data) u1))
    (new-average (/ (+ (* (get average-condition current-data) (get total-inspections current-data)) condition) new-total))
  )
    (map-set location-coverage {lat: lat, lng: lng}
      (merge current-data {
        total-inspections: new-total,
        latest-inspection: stacks-block-height,
        average-condition: new-average,
        coverage-score: (if (> (* new-total u2) u100) u100 (* new-total u2))
      })
    )
  )
)

;; Update inspector reputation based on validation results
(define-private (update-inspector-reputation (inspector principal) (accuracy-bonus uint))
  (match (map-get? inspectors inspector)
    inspector-data
      (let (
        (new-score (if (> (+ (get accuracy-score inspector-data) accuracy-bonus) u1000) u1000 (+ (get accuracy-score inspector-data) accuracy-bonus)))
        (new-reputation (+ (get reputation-points inspector-data) (/ accuracy-bonus u2)))
      )
        (map-set inspectors inspector
          (merge inspector-data {
            accuracy-score: new-score,
            reputation-points: new-reputation
          })
        )
      )
    false
  )
)

;; Calculate urgency score based on condition and context
(define-private (calculate-urgency-score (condition uint) (weather (string-ascii 100)))
  (let ((base-urgency (* (- u6 condition) u20))) ;; Higher urgency for worse conditions
    (if (> (len weather) u0)
      (+ base-urgency u10) ;; Weather info adds urgency
      base-urgency
    )
  )
)

;; Increment system metric counters
(define-private (increment-metric (metric-name (string-ascii 30)))
  (let ((current-value (default-to u0 (map-get? system-metrics metric-name))))
    (map-set system-metrics metric-name (+ current-value u1))
  )
)

;; ================================
;; INSPECTOR MANAGEMENT
;; ================================

;; Register new community inspector
(define-public (register-inspector (name (string-ascii 100)) (specialization (string-ascii 50)))
  (begin
    (asserts! (var-get system-active) err-unauthorized)
    (asserts! (is-none (map-get? inspectors tx-sender)) err-already-exists)
    (asserts! (> (len name) u0) err-invalid-input)
    
    (map-set inspectors tx-sender {
      name: name,
      verification-level: level-community,
      total-inspections: u0,
      accuracy-score: u800, ;; Start with good score
      reputation-points: u0,
      joined-at: stacks-block-height,
      active: true,
      specialization: specialization
    })
    
    (var-set total-inspectors (+ (var-get total-inspectors) u1))
    (increment-metric "inspectors-registered")
    (ok true)
  )
)

;; Update inspector verification level (admin only)
(define-public (update-verification-level (inspector principal) (new-level uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-some (map-get? inspectors inspector)) err-not-found)
    (asserts! (and (>= new-level level-community) (<= new-level level-authority)) err-invalid-input)
    
    (map-set inspectors inspector
      (merge (unwrap! (map-get? inspectors inspector) err-not-found)
        {verification-level: new-level}
      )
    )
    (ok true)
  )
)

;; ================================
;; INSPECTION REPORTING
;; ================================

;; Submit drainage inspection report
(define-public (submit-inspection 
  (location-lat int)
  (location-lng int)
  (condition-level uint)
  (description (string-ascii 500))
  (evidence-hash (string-ascii 64))
  (weather-conditions (string-ascii 100))
)
  (let (
    (inspection-id (var-get next-inspection-id))
    (inspector-data (unwrap! (map-get? inspectors tx-sender) err-unauthorized))
    (urgency-score (calculate-urgency-score condition-level weather-conditions))
  )
    (asserts! (var-get system-active) err-unauthorized)
    (asserts! (get active inspector-data) err-unauthorized)
    (asserts! (and (>= condition-level condition-critical) (<= condition-level condition-excellent)) err-invalid-input)
    (asserts! (> (len description) u10) err-invalid-input)
    (asserts! (not (has-recent-inspection location-lat location-lng)) err-duplicate-report)
    
    ;; Create inspection record
    (map-set inspections inspection-id {
      inspector: tx-sender,
      location-lat: location-lat,
      location-lng: location-lng,
      condition-level: condition-level,
      urgency-score: urgency-score,
      description: description,
      evidence-hash: evidence-hash,
      weather-conditions: weather-conditions,
      submitted-at: stacks-block-height,
      status: status-pending,
      validation-count: u0,
      dispute-count: u0,
      resolved-at: none,
      municipal-response: none
    })
    
    ;; Update inspector statistics
    (map-set inspectors tx-sender
      (merge inspector-data
        {total-inspections: (+ (get total-inspections inspector-data) u1)}
      )
    )
    
    ;; Update location coverage
    (update-location-coverage location-lat location-lng condition-level)
    
    ;; Create alert for critical conditions
    (if (is-eq condition-level condition-critical)
      (unwrap-panic (create-critical-alert inspection-id location-lat location-lng description))
      u0
    )
    
    (var-set next-inspection-id (+ inspection-id u1))
    (increment-metric "inspections-submitted")
    (ok inspection-id)
  )
)

;; Create critical condition alert
(define-private (create-critical-alert (inspection-id uint) (lat int) (lng int) (description (string-ascii 500)))
  (let ((alert-id (var-get next-alert-id)))
    (map-set area-alerts alert-id {
      location-lat: lat,
      location-lng: lng,
      alert-type: "CRITICAL_DRAINAGE",
      severity-level: u5,
      description: (unwrap-panic (as-max-len? description u300)),
      created-at: stacks-block-height,
      expires-at: (+ stacks-block-height u2160), ;; 15 days
      confirmed: false,
      affected-area: u500 ;; 500 meter radius
    })
    (var-set next-alert-id (+ alert-id u1))
    (increment-metric "critical-alerts")
    (ok alert-id)
  )
)

;; ================================
;; VALIDATION SYSTEM
;; ================================

;; Validate inspection report
(define-public (validate-inspection 
  (inspection-id uint)
  (validation-score uint)
  (confidence-level uint)
  (feedback (string-ascii 200))
  (stake-amount uint)
)
  (let (
    (inspection (unwrap! (map-get? inspections inspection-id) err-not-found))
    (inspector-data (unwrap! (map-get? inspectors tx-sender) err-unauthorized))
  )
    (asserts! (var-get system-active) err-unauthorized)
    (asserts! (get active inspector-data) err-unauthorized)
    (asserts! (not (is-eq (get inspector inspection) tx-sender)) err-unauthorized) ;; Can't validate own report
    (asserts! (is-eq (get status inspection) status-pending) err-validation-closed)
    (asserts! (>= stake-amount (var-get validation-required-stake)) err-insufficient-stake)
    (asserts! (and (>= validation-score u1) (<= validation-score u10)) err-invalid-input)
    (asserts! (and (>= confidence-level u1) (<= confidence-level u10)) err-invalid-input)
    
    ;; Record validation
    (map-set validations {inspection-id: inspection-id, validator: tx-sender} {
      validation-score: validation-score,
      confidence-level: confidence-level,
      feedback: feedback,
      submitted-at: stacks-block-height,
      stake-amount: stake-amount
    })
    
    ;; Update inspection validation count
    (map-set inspections inspection-id
      (merge inspection {
        validation-count: (+ (get validation-count inspection) u1)
      })
    )
    
    ;; Update community fund with stake
    (var-set community-fund (+ (var-get community-fund) stake-amount))
    
    ;; Auto-validate if enough positive validations
    (if (and (>= (get validation-count inspection) u3) (>= validation-score u7))
      (try! (finalize-validation inspection-id))
      true
    )
    
    (increment-metric "validations-submitted")
    (ok true)
  )
)

;; Finalize validation process
(define-private (finalize-validation (inspection-id uint))
  (let ((inspection (unwrap! (map-get? inspections inspection-id) err-not-found)))
    (map-set inspections inspection-id
      (merge inspection {
        status: status-validated,
        resolved-at: (some stacks-block-height)
      })
    )
    
    ;; Update inspector reputation
    (update-inspector-reputation (get inspector inspection) u50)
    (increment-metric "inspections-validated")
    (ok true)
  )
)

;; ================================
;; MUNICIPAL RESPONSE
;; ================================

;; Municipal authority response to inspection
(define-public (municipal-response 
  (inspection-id uint)
  (response-message (string-ascii 300))
  (action-planned bool)
)
  (let ((inspection (unwrap! (map-get? inspections inspection-id) err-not-found)))
    ;; In a real system, we'd verify municipal authority status
    (asserts! (is-some (map-get? inspectors tx-sender)) err-unauthorized)
    
    (map-set inspections inspection-id
      (merge inspection {
        municipal-response: (some response-message),
        status: (if action-planned status-resolved status-archived)
      })
    )
    
    (increment-metric "municipal-responses")
    (ok true)
  )
)

;; ================================
;; READ-ONLY FUNCTIONS
;; ================================

;; Get inspection details
(define-read-only (get-inspection (inspection-id uint))
  (map-get? inspections inspection-id)
)

;; Get inspector profile
(define-read-only (get-inspector (inspector principal))
  (map-get? inspectors inspector)
)

;; Get location coverage data
(define-read-only (get-location-coverage (lat int) (lng int))
  (map-get? location-coverage {lat: lat, lng: lng})
)

;; Get validation details
(define-read-only (get-validation (inspection-id uint) (validator principal))
  (map-get? validations {inspection-id: inspection-id, validator: validator})
)

;; Get area alert
(define-read-only (get-area-alert (alert-id uint))
  (map-get? area-alerts alert-id)
)

;; Get system statistics
(define-read-only (get-system-metric (metric-name (string-ascii 30)))
  (map-get? system-metrics metric-name)
)

;; Get system status
(define-read-only (get-system-status)
  {
    total-inspectors: (var-get total-inspectors),
    total-inspections: (- (var-get next-inspection-id) u1),
    total-alerts: (- (var-get next-alert-id) u1),
    community-fund: (var-get community-fund),
    system-active: (var-get system-active)
  }
)

;; Check if location needs inspection
(define-read-only (needs-inspection (lat int) (lng int))
  (not (has-recent-inspection lat lng))
)
