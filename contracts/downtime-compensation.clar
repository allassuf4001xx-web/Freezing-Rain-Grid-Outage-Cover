;; downtime-compensation
;; Payout by duration of outage and affected customer classes

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-unauthorized (err u301))
(define-constant err-invalid-data (err u302))
(define-constant err-not-found (err u303))
(define-constant err-already-paid (err u304))
(define-constant err-insufficient-funds (err u305))
(define-constant err-policy-inactive (err u306))
(define-constant err-claim-rejected (err u307))

;; Customer class types
(define-constant class-residential u1)
(define-constant class-commercial u2)
(define-constant class-industrial u3)

;; Policy status
(define-constant status-active u1)
(define-constant status-inactive u2)
(define-constant status-suspended u3)

;; Data variables
(define-data-var next-policy-id uint u1)
(define-data-var next-claim-id uint u1)
(define-data-var total-pool-balance uint u0)
(define-data-var base-rate-per-minute uint u100) ;; micro-STX per minute per customer

;; Policy multipliers by customer class
(define-map class-multipliers
  uint
  uint
)

;; Insurance policies
(define-map policies
  uint
  {
    utility: principal,
    coverage-amount: uint,
    premium-paid: uint,
    start-block: uint,
    end-block: uint,
    customer-class: uint,
    total-customers: uint,
    max-payout-per-event: uint,
    status: uint
  }
)

;; Claims tracking
(define-map claims
  uint
  {
    policy-id: uint,
    outage-id: uint,
    weather-report-id: uint,
    claimant: principal,
    claim-time: uint,
    customers-affected: uint,
    duration-minutes: uint,
    calculated-payout: uint,
    approved: bool,
    paid: bool
  }
)

;; Utility to policies mapping
(define-map utility-policies
  principal
  (list 50 uint)
)

;; Policy statistics
(define-map policy-stats
  uint
  {
    total-claims: uint,
    total-paid: uint,
    last-claim-time: uint
  }
)

;; Pool contributions
(define-map pool-contributions
  principal
  uint
)

;; Initialize class multipliers
(map-set class-multipliers class-residential u100)
(map-set class-multipliers class-commercial u150)
(map-set class-multipliers class-industrial u200)

;; Read-only functions

(define-read-only (get-policy (policy-id uint))
  (ok (map-get? policies policy-id))
)

(define-read-only (get-claim (claim-id uint))
  (ok (map-get? claims claim-id))
)

(define-read-only (get-utility-policies (utility principal))
  (ok (default-to (list) (map-get? utility-policies utility)))
)

(define-read-only (get-policy-stats (policy-id uint))
  (ok (map-get? policy-stats policy-id))
)

(define-read-only (get-pool-balance)
  (ok (var-get total-pool-balance))
)

(define-read-only (get-class-multiplier (class-type uint))
  (ok (default-to u100 (map-get? class-multipliers class-type)))
)

(define-read-only (calculate-payout
  (customers-affected uint)
  (duration-minutes uint)
  (customer-class uint)
  (max-payout uint)
)
  (let
    (
      (base-rate (var-get base-rate-per-minute))
      (multiplier (default-to u100 (map-get? class-multipliers customer-class)))
      (raw-payout (/ (* (* customers-affected duration-minutes) base-rate multiplier) u10000))
    )
    (ok (if (> raw-payout max-payout) max-payout raw-payout))
  )
)

(define-read-only (calculate-premium
  (coverage-amount uint)
  (total-customers uint)
  (customer-class uint)
  (duration-blocks uint)
)
  (let
    (
      (base-premium (/ (* coverage-amount u5) u100)) ;; 5% of coverage
      (class-factor (default-to u100 (map-get? class-multipliers customer-class)))
      (customer-factor (/ total-customers u100))
      (duration-factor (/ duration-blocks u4320)) ;; Normalize to ~30 days
    )
    (ok (/ (* (* base-premium class-factor) (+ customer-factor duration-factor)) u10000))
  )
)

(define-read-only (validate-claim
  (policy-id uint)
  (customers-affected uint)
  (duration-minutes uint)
)
  (let
    (
      (policy (unwrap! (map-get? policies policy-id) err-not-found))
      (payout (unwrap! (calculate-payout customers-affected duration-minutes (get customer-class policy) (get max-payout-per-event policy)) err-invalid-data))
    )
    (ok {
      valid: (and
        (is-eq (get status policy) status-active)
        (<= payout (get coverage-amount policy))
        (<= stacks-block-height (get end-block policy))
        (>= stacks-block-height (get start-block policy))
      ),
      payout: payout,
      coverage-remaining: (get coverage-amount policy)
    })
  )
)

;; Public functions

(define-public (update-base-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set base-rate-per-minute new-rate))
  )
)

(define-public (update-class-multiplier (class-type uint) (multiplier uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= class-type class-industrial) err-invalid-data)
    (ok (map-set class-multipliers class-type multiplier))
  )
)

(define-public (create-policy
  (coverage-amount uint)
  (customer-class uint)
  (total-customers uint)
  (duration-blocks uint)
  (max-payout-per-event uint)
)
  (let
    (
      (policy-id (var-get next-policy-id))
      (premium (unwrap! (calculate-premium coverage-amount total-customers customer-class duration-blocks) err-invalid-data))
      (start-block stacks-block-height)
      (end-block (+ stacks-block-height duration-blocks))
    )
    (asserts! (> coverage-amount u0) err-invalid-data)
    (asserts! (<= customer-class class-industrial) err-invalid-data)
    (asserts! (> total-customers u0) err-invalid-data)
    (asserts! (> duration-blocks u0) err-invalid-data)
    
    ;; Transfer premium to contract
    (try! (stx-transfer? premium tx-sender (as-contract tx-sender)))
    
    ;; Create policy
    (map-set policies policy-id {
      utility: tx-sender,
      coverage-amount: coverage-amount,
      premium-paid: premium,
      start-block: start-block,
      end-block: end-block,
      customer-class: customer-class,
      total-customers: total-customers,
      max-payout-per-event: max-payout-per-event,
      status: status-active
    })
    
    ;; Track utility policies
    (map-set utility-policies tx-sender
      (unwrap! (as-max-len? (append (default-to (list) (map-get? utility-policies tx-sender)) policy-id) u50) err-invalid-data)
    )
    
    ;; Initialize policy stats
    (map-set policy-stats policy-id {
      total-claims: u0,
      total-paid: u0,
      last-claim-time: u0
    })
    
    ;; Add premium to pool
    (var-set total-pool-balance (+ (var-get total-pool-balance) premium))
    (map-set pool-contributions tx-sender
      (+ (default-to u0 (map-get? pool-contributions tx-sender)) premium)
    )
    
    (var-set next-policy-id (+ policy-id u1))
    (ok policy-id)
  )
)

(define-public (submit-claim
  (policy-id uint)
  (outage-id uint)
  (weather-report-id uint)
  (customers-affected uint)
  (duration-minutes uint)
)
  (let
    (
      (claim-id (var-get next-claim-id))
      (policy (unwrap! (map-get? policies policy-id) err-not-found))
      (payout (unwrap! (calculate-payout customers-affected duration-minutes (get customer-class policy) (get max-payout-per-event policy)) err-invalid-data))
    )
    (asserts! (is-eq tx-sender (get utility policy)) err-unauthorized)
    (asserts! (is-eq (get status policy) status-active) err-policy-inactive)
    (asserts! (>= stacks-block-height (get start-block policy)) err-invalid-data)
    (asserts! (<= stacks-block-height (get end-block policy)) err-invalid-data)
    (asserts! (> customers-affected u0) err-invalid-data)
    (asserts! (> duration-minutes u0) err-invalid-data)
    
    ;; Create claim
    (map-set claims claim-id {
      policy-id: policy-id,
      outage-id: outage-id,
      weather-report-id: weather-report-id,
      claimant: tx-sender,
      claim-time: stacks-block-height,
      customers-affected: customers-affected,
      duration-minutes: duration-minutes,
      calculated-payout: payout,
      approved: false,
      paid: false
    })
    
    ;; Update policy stats
    (match (map-get? policy-stats policy-id)
      stats (map-set policy-stats policy-id {
        total-claims: (+ (get total-claims stats) u1),
        total-paid: (get total-paid stats),
        last-claim-time: stacks-block-height
      })
      false
    )
    
    (var-set next-claim-id (+ claim-id u1))
    (ok claim-id)
  )
)

(define-public (approve-claim (claim-id uint))
  (let
    (
      (claim (unwrap! (map-get? claims claim-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (get approved claim)) err-already-paid)
    
    (ok (map-set claims claim-id (merge claim { approved: true })))
  )
)

(define-public (execute-payout (claim-id uint))
  (let
    (
      (claim (unwrap! (map-get? claims claim-id) err-not-found))
      (policy (unwrap! (map-get? policies (get policy-id claim)) err-not-found))
      (payout (get calculated-payout claim))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get approved claim) err-claim-rejected)
    (asserts! (not (get paid claim)) err-already-paid)
    (asserts! (>= (var-get total-pool-balance) payout) err-insufficient-funds)
    
    ;; Transfer payout
    (try! (as-contract (stx-transfer? payout tx-sender (get claimant claim))))
    
    ;; Mark claim as paid
    (map-set claims claim-id (merge claim { paid: true }))
    
    ;; Update pool balance
    (var-set total-pool-balance (- (var-get total-pool-balance) payout))
    
    ;; Update policy stats
    (match (map-get? policy-stats (get policy-id claim))
      stats (map-set policy-stats (get policy-id claim)
        (merge stats { total-paid: (+ (get total-paid stats) payout) })
      )
      false
    )
    
    (ok payout)
  )
)

(define-public (suspend-policy (policy-id uint))
  (let
    (
      (policy (unwrap! (map-get? policies policy-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set policies policy-id (merge policy { status: status-suspended })))
  )
)

(define-public (reactivate-policy (policy-id uint))
  (let
    (
      (policy (unwrap! (map-get? policies policy-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set policies policy-id (merge policy { status: status-active })))
  )
)


