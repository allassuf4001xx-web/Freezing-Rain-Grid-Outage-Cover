;; outage-attestation
;; Utility SAIDI/SAIFI event attestations and feeder outages

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-unauthorized (err u201))
(define-constant err-invalid-data (err u202))
(define-constant err-not-found (err u203))
(define-constant err-already-attested (err u204))
(define-constant err-time-invalid (err u205))

;; Customer class types
(define-constant class-residential u1)
(define-constant class-commercial u2)
(define-constant class-industrial u3)

;; Outage severity levels
(define-constant severity-low u1)
(define-constant severity-medium u2)
(define-constant severity-high u3)
(define-constant severity-critical u4)

;; Data variables
(define-data-var next-outage-id uint u1)
(define-data-var minimum-customers-affected uint u10)
(define-data-var minimum-duration-minutes uint u30)

;; Authorized utility attestors
(define-map authorized-utilities principal bool)

;; Outage event records
(define-map outage-events
  uint
  {
    utility: principal,
    report-time: uint,
    outage-start: uint,
    outage-end: uint,
    feeder-id: (string-ascii 50),
    customers-affected: uint,
    customer-class: uint,
    saidi-impact: uint,
    saifi-impact: uint,
    cause-weather-event-id: (optional uint),
    severity: uint,
    verified: bool,
    compensation-paid: bool
  }
)

;; Feeder tracking
(define-map feeder-outages
  (string-ascii 50)
  (list 100 uint)
)

;; Utility statistics
(define-map utility-stats
  principal
  {
    total-outages: uint,
    total-customers-affected: uint,
    average-duration: uint,
    verified-outages: uint,
    last-outage-time: uint
  }
)

;; Customer class impact tracking
(define-map class-impacts
  { outage-id: uint, class-type: uint }
  {
    customers: uint,
    duration-minutes: uint,
    estimated-loss: uint
  }
)

;; Initialize contract owner as authorized utility
(map-set authorized-utilities contract-owner true)

;; Read-only functions

(define-read-only (get-outage (outage-id uint))
  (ok (map-get? outage-events outage-id))
)

(define-read-only (is-authorized-utility (utility principal))
  (default-to false (map-get? authorized-utilities utility))
)

(define-read-only (get-utility-stats (utility principal))
  (ok (map-get? utility-stats utility))
)

(define-read-only (get-feeder-outages (feeder-id (string-ascii 50)))
  (ok (default-to (list) (map-get? feeder-outages feeder-id)))
)

(define-read-only (get-class-impact (outage-id uint) (class-type uint))
  (ok (map-get? class-impacts { outage-id: outage-id, class-type: class-type }))
)

(define-read-only (calculate-saidi (customers-affected uint) (duration-minutes uint) (total-customers uint))
  (ok (/ (* customers-affected duration-minutes) total-customers))
)

(define-read-only (calculate-saifi (customers-affected uint) (total-customers uint))
  (ok (/ (* customers-affected u100) total-customers))
)

(define-read-only (determine-severity (customers uint) (duration uint))
  (let
    (
      (impact-score (+ (/ customers u100) (/ duration u60)))
    )
    (if (< impact-score u50)
      (ok severity-low)
      (if (< impact-score u200)
        (ok severity-medium)
        (if (< impact-score u500)
          (ok severity-high)
          (ok severity-critical)
        )
      )
    )
  )
)

(define-read-only (validate-outage (outage-id uint))
  (let
    (
      (outage (unwrap! (map-get? outage-events outage-id) err-not-found))
      (min-customers (var-get minimum-customers-affected))
      (min-duration (var-get minimum-duration-minutes))
      (duration (- (get outage-end outage) (get outage-start outage)))
    )
    (ok {
      valid: (and 
        (>= (get customers-affected outage) min-customers)
        (>= duration min-duration)
        (< (get outage-start outage) (get outage-end outage))
      ),
      customers: (get customers-affected outage),
      duration: duration,
      severity: (get severity outage)
    })
  )
)

;; Public functions

(define-public (authorize-utility (utility principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-utilities utility true))
  )
)

(define-public (revoke-utility (utility principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-utilities utility false))
  )
)

(define-public (update-thresholds (min-customers uint) (min-duration uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set minimum-customers-affected min-customers)
    (var-set minimum-duration-minutes min-duration)
    (ok true)
  )
)

(define-public (submit-outage-attestation
  (outage-start uint)
  (outage-end uint)
  (feeder-id (string-ascii 50))
  (customers-affected uint)
  (customer-class uint)
  (total-customers uint)
  (weather-event-id (optional uint))
)
  (let
    (
      (outage-id (var-get next-outage-id))
      (duration (- outage-end outage-start))
      (saidi (unwrap! (calculate-saidi customers-affected duration total-customers) err-invalid-data))
      (saifi (unwrap! (calculate-saifi customers-affected total-customers) err-invalid-data))
      (severity (unwrap! (determine-severity customers-affected duration) err-invalid-data))
    )
    (asserts! (is-authorized-utility tx-sender) err-unauthorized)
    (asserts! (< outage-start outage-end) err-time-invalid)
    (asserts! (> customers-affected u0) err-invalid-data)
    (asserts! (<= customer-class class-industrial) err-invalid-data)
    
    ;; Store outage event
    (map-set outage-events outage-id {
      utility: tx-sender,
      report-time: stacks-block-height,
      outage-start: outage-start,
      outage-end: outage-end,
      feeder-id: feeder-id,
      customers-affected: customers-affected,
      customer-class: customer-class,
      saidi-impact: saidi,
      saifi-impact: saifi,
      cause-weather-event-id: weather-event-id,
      severity: severity,
      verified: false,
      compensation-paid: false
    })
    
    ;; Track feeder outages
    (map-set feeder-outages feeder-id
      (unwrap! (as-max-len? (append (default-to (list) (map-get? feeder-outages feeder-id)) outage-id) u100) err-invalid-data)
    )
    
    ;; Update utility stats
    (match (map-get? utility-stats tx-sender)
      stats (map-set utility-stats tx-sender {
        total-outages: (+ (get total-outages stats) u1),
        total-customers-affected: (+ (get total-customers-affected stats) customers-affected),
        average-duration: (/ (+ (* (get average-duration stats) (get total-outages stats)) duration) (+ (get total-outages stats) u1)),
        verified-outages: (get verified-outages stats),
        last-outage-time: stacks-block-height
      })
      (map-set utility-stats tx-sender {
        total-outages: u1,
        total-customers-affected: customers-affected,
        average-duration: duration,
        verified-outages: u0,
        last-outage-time: stacks-block-height
      })
    )
    
    (var-set next-outage-id (+ outage-id u1))
    (ok outage-id)
  )
)

(define-public (verify-outage (outage-id uint))
  (let
    (
      (outage (unwrap! (map-get? outage-events outage-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (get verified outage)) err-already-attested)
    
    (map-set outage-events outage-id (merge outage { verified: true }))
    
    ;; Update utility verified count
    (match (map-get? utility-stats (get utility outage))
      stats (map-set utility-stats (get utility outage)
        (merge stats { verified-outages: (+ (get verified-outages stats) u1) })
      )
      false
    )
    
    (ok true)
  )
)

(define-public (mark-compensation-paid (outage-id uint))
  (let
    (
      (outage (unwrap! (map-get? outage-events outage-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get verified outage) err-unauthorized)
    
    (ok (map-set outage-events outage-id (merge outage { compensation-paid: true })))
  )
)

(define-public (record-class-impact
  (outage-id uint)
  (class-type uint)
  (customers uint)
  (duration-minutes uint)
  (estimated-loss uint)
)
  (begin
    (asserts! (is-authorized-utility tx-sender) err-unauthorized)
    (asserts! (<= class-type class-industrial) err-invalid-data)
    
    (ok (map-set class-impacts
      { outage-id: outage-id, class-type: class-type }
      {
        customers: customers,
        duration-minutes: duration-minutes,
        estimated-loss: estimated-loss
      }
    ))
  )
)


