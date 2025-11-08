;; freezing-rain-accretion-oracle
;; Dual-pol radar, surface obs, and model-based ice accretion oracle

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-unauthorized (err u101))
(define-constant err-invalid-data (err u102))
(define-constant err-duplicate-report (err u103))
(define-constant err-not-found (err u104))
(define-constant err-threshold-not-met (err u105))

;; Severity levels for ice accumulation
(define-constant severity-minimal u0)
(define-constant severity-minor u1)
(define-constant severity-moderate u2)
(define-constant severity-major u3)
(define-constant severity-severe u4)

;; Data variables
(define-data-var next-report-id uint u1)
(define-data-var minimum-accretion-threshold uint u5) ;; millimeters

;; Define authorized data providers
(define-map authorized-providers principal bool)

;; Weather report structure
(define-map weather-reports
  uint
  {
    provider: principal,
    timestamp: uint,
    latitude: int,
    longitude: int,
    ice-accretion-mm: uint,
    temperature-celsius: int,
    wind-speed-kmh: uint,
    precipitation-rate: uint,
    radar-reflectivity: uint,
    model-prediction: uint,
    severity: uint,
    verified: bool
  }
)

;; Track reports by location and time
(define-map location-reports
  { latitude: int, longitude: int, time-bucket: uint }
  (list 50 uint)
)

;; Provider reputation tracking
(define-map provider-stats
  principal
  {
    total-reports: uint,
    verified-reports: uint,
    last-report-time: uint
  }
)

;; Initialize contract owner as authorized provider
(map-set authorized-providers contract-owner true)

;; Read-only functions

(define-read-only (get-report (report-id uint))
  (ok (map-get? weather-reports report-id))
)

(define-read-only (is-authorized (provider principal))
  (default-to false (map-get? authorized-providers provider))
)

(define-read-only (get-provider-stats (provider principal))
  (ok (map-get? provider-stats provider))
)

(define-read-only (get-minimum-threshold)
  (ok (var-get minimum-accretion-threshold))
)

(define-read-only (calculate-severity (accretion uint))
  (if (< accretion u5)
    (ok severity-minimal)
    (if (< accretion u10)
      (ok severity-minor)
      (if (< accretion u20)
        (ok severity-moderate)
        (if (< accretion u35)
          (ok severity-major)
          (ok severity-severe)
        )
      )
    )
  )
)

(define-read-only (check-trigger-conditions (report-id uint))
  (let
    (
      (report (unwrap! (map-get? weather-reports report-id) err-not-found))
      (threshold (var-get minimum-accretion-threshold))
    )
    (ok {
      triggered: (>= (get ice-accretion-mm report) threshold),
      accretion: (get ice-accretion-mm report),
      severity: (get severity report),
      verified: (get verified report)
    })
  )
)

(define-read-only (get-location-reports (lat int) (lon int) (time-bucket uint))
  (ok (default-to (list) (map-get? location-reports { latitude: lat, longitude: lon, time-bucket: time-bucket })))
)

;; Public functions

(define-public (authorize-provider (provider principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-providers provider true))
  )
)

(define-public (revoke-provider (provider principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-providers provider false))
  )
)

(define-public (update-minimum-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set minimum-accretion-threshold new-threshold))
  )
)

(define-public (submit-weather-report
  (latitude int)
  (longitude int)
  (ice-accretion-mm uint)
  (temperature-celsius int)
  (wind-speed-kmh uint)
  (precipitation-rate uint)
  (radar-reflectivity uint)
  (model-prediction uint)
)
  (let
    (
      (report-id (var-get next-report-id))
      (severity (unwrap! (calculate-severity ice-accretion-mm) err-invalid-data))
      (time-bucket (/ stacks-block-height u144)) ;; Approximate daily buckets
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (asserts! (> ice-accretion-mm u0) err-invalid-data)
    (asserts! (> radar-reflectivity u0) err-invalid-data)
    
    ;; Store weather report
    (map-set weather-reports report-id {
      provider: tx-sender,
      timestamp: stacks-block-height,
      latitude: latitude,
      longitude: longitude,
      ice-accretion-mm: ice-accretion-mm,
      temperature-celsius: temperature-celsius,
      wind-speed-kmh: wind-speed-kmh,
      precipitation-rate: precipitation-rate,
      radar-reflectivity: radar-reflectivity,
      model-prediction: model-prediction,
      severity: severity,
      verified: false
    })
    
    ;; Update location tracking
    (map-set location-reports
      { latitude: latitude, longitude: longitude, time-bucket: time-bucket }
      (unwrap! (as-max-len? (append (default-to (list) (map-get? location-reports { latitude: latitude, longitude: longitude, time-bucket: time-bucket })) report-id) u50) err-invalid-data)
    )
    
    ;; Update provider stats
    (match (map-get? provider-stats tx-sender)
      stats (map-set provider-stats tx-sender {
        total-reports: (+ (get total-reports stats) u1),
        verified-reports: (get verified-reports stats),
        last-report-time: stacks-block-height
      })
      (map-set provider-stats tx-sender {
        total-reports: u1,
        verified-reports: u0,
        last-report-time: stacks-block-height
      })
    )
    
    (var-set next-report-id (+ report-id u1))
    (ok report-id)
  )
)

(define-public (verify-report (report-id uint))
  (let
    (
      (report (unwrap! (map-get? weather-reports report-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (get verified report)) err-duplicate-report)
    
    ;; Mark report as verified
    (map-set weather-reports report-id (merge report { verified: true }))
    
    ;; Update provider verified count
    (match (map-get? provider-stats (get provider report))
      stats (map-set provider-stats (get provider report) {
        total-reports: (get total-reports stats),
        verified-reports: (+ (get verified-reports stats) u1),
        last-report-time: (get last-report-time stats)
      })
      false
    )
    
    (ok true)
  )
)

(define-public (batch-verify-reports (report-ids (list 10 uint)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map verify-single-report report-ids))
  )
)

(define-private (verify-single-report (report-id uint))
  (match (map-get? weather-reports report-id)
    report
      (if (not (get verified report))
        (begin
          (map-set weather-reports report-id (merge report { verified: true }))
          true
        )
        false
      )
    false
  )
)


