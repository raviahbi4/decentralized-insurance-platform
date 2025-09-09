;; claim-settlement
;; Smart contract to automate claims validation and payouts for insurance policies

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-invalid-claim (err u202))
(define-constant err-claim-exists (err u203))
(define-constant err-insufficient-funds (err u204))
(define-constant err-claim-rejected (err u205))
(define-constant err-claim-expired (err u206))
(define-constant err-unauthorized (err u207))
(define-constant err-invalid-amount (err u208))

;; Claim status enumeration
(define-constant CLAIM-PENDING u1)
(define-constant CLAIM-APPROVED u2)
(define-constant CLAIM-REJECTED u3)
(define-constant CLAIM-PAID u4)
(define-constant CLAIM-DISPUTED u5)

;; Claim types
(define-constant CLAIM-TYPE-ACCIDENT u1)
(define-constant CLAIM-TYPE-THEFT u2)
(define-constant CLAIM-TYPE-NATURAL-DISASTER u3)
(define-constant CLAIM-TYPE-MEDICAL u4)
(define-constant CLAIM-TYPE-OTHER u5)

;; data vars
(define-data-var next-claim-id uint u1)
(define-data-var total-claims uint u0)
(define-data-var total-payouts uint u0)
(define-data-var claims-fund uint u0)

;; data maps

;; Main claims registry
(define-map claims
  { claim-id: uint }
  {
    policy-id: uint,
    claimant: principal,
    claim-amount: uint,
    claim-type: uint,
    evidence-hash: (string-ascii 64),
    submission-block: uint,
    review-deadline: uint,
    status: uint,
    reviewer: (optional principal),
    payout-amount: uint,
    resolution-block: (optional uint),
    dispute-reason: (optional (string-ascii 200))
  }
)

;; Claims by policy tracking
(define-map policy-claims
  { policy-id: uint }
  { claim-ids: (list 50 uint), total-claimed: uint }
)

;; Reviewer assignments
(define-map claim-reviewers
  { claim-id: uint }
  { assigned-reviewer: principal, assignment-block: uint }
)

;; Authorized reviewers
(define-map authorized-reviewers
  { reviewer: principal }
  { active: bool, claims-reviewed: uint, approval-rate: uint }
)

;; Dispute tracking
(define-map claim-disputes
  { claim-id: uint }
  {
    disputer: principal,
    dispute-block: uint,
    resolution-status: uint,
    arbitrator: (optional principal)
  }
)

;; private functions

;; Check if claim exists
(define-private (claim-exists (claim-id uint))
  (is-some (map-get? claims { claim-id: claim-id }))
)

;; Calculate review deadline (7 days from submission)
(define-private (calculate-review-deadline)
  (+ stacks-block-height u1008) ;; Approximately 7 days (144 blocks/day * 7)
)

;; Check if reviewer is authorized
(define-private (is-authorized-reviewer (reviewer principal))
  (match (map-get? authorized-reviewers { reviewer: reviewer })
    reviewer-data (get active reviewer-data)
    false
  )
)

;; Validate claim parameters
(define-private (validate-claim-params (policy-id uint) (claim-amount uint) (claim-type uint))
  (and 
    (> policy-id u0)
    (> claim-amount u0)
    (and (>= claim-type u1) (<= claim-type u5))
  )
)

;; Update policy claims tracking
(define-private (update-policy-claims (policy-id uint) (claim-id uint) (amount uint))
  (let 
    (
      (current-data (default-to { claim-ids: (list), total-claimed: u0 }
                    (map-get? policy-claims { policy-id: policy-id })))
      (updated-claim-ids (unwrap! (as-max-len? (append (get claim-ids current-data) claim-id) u50) false))
    )
    (map-set policy-claims
      { policy-id: policy-id }
      {
        claim-ids: updated-claim-ids,
        total-claimed: (+ (get total-claimed current-data) amount)
      }
    )
    true
  )
)

;; Calculate payout amount based on claim validation
(define-private (calculate-payout (claim-amount uint) (approval-percentage uint))
  (/ (* claim-amount approval-percentage) u100)
)

;; public functions

;; Submit a new insurance claim
(define-public (submit-claim
  (policy-id uint)
  (claim-amount uint)
  (claim-type uint)
  (evidence-hash (string-ascii 64))
  )
  (let 
    (
      (claim-id (var-get next-claim-id))
      (review-deadline (calculate-review-deadline))
    )
    (asserts! (validate-claim-params policy-id claim-amount claim-type) err-invalid-claim)
    
    ;; Store the claim
    (map-set claims
      { claim-id: claim-id }
      {
        policy-id: policy-id,
        claimant: tx-sender,
        claim-amount: claim-amount,
        claim-type: claim-type,
        evidence-hash: evidence-hash,
        submission-block: stacks-block-height,
        review-deadline: review-deadline,
        status: CLAIM-PENDING,
        reviewer: none,
        payout-amount: u0,
        resolution-block: none,
        dispute-reason: none
      }
    )
    
    ;; Update tracking
    (update-policy-claims policy-id claim-id claim-amount)
    (var-set next-claim-id (+ claim-id u1))
    (var-set total-claims (+ (var-get total-claims) u1))
    
    (ok claim-id)
  )
)

;; Assign reviewer to claim (owner only)
(define-public (assign-reviewer (claim-id uint) (reviewer principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (claim-exists claim-id) err-not-found)
    (asserts! (is-authorized-reviewer reviewer) err-unauthorized)
    
    (let 
      (
        (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-not-found))
      )
      (asserts! (is-eq (get status claim) CLAIM-PENDING) err-invalid-claim)
      
      ;; Assign reviewer
      (map-set claim-reviewers
        { claim-id: claim-id }
        { assigned-reviewer: reviewer, assignment-block: stacks-block-height }
      )
      
      ;; Update claim with reviewer
      (map-set claims
        { claim-id: claim-id }
        (merge claim { reviewer: (some reviewer) })
      )
      
      (ok true)
    )
  )
)

;; Review and approve/reject claim
(define-public (review-claim 
  (claim-id uint) 
  (approve bool) 
  (payout-percentage uint)
  (notes (optional (string-ascii 200)))
  )
  (begin
    (asserts! (claim-exists claim-id) err-not-found)
    
    (let 
      (
        (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-not-found))
        (reviewer-assignment (map-get? claim-reviewers { claim-id: claim-id }))
      )
      ;; Check if sender is assigned reviewer
      (asserts! (match reviewer-assignment
                assignment (is-eq tx-sender (get assigned-reviewer assignment))
                false
               ) err-unauthorized)
      
      (asserts! (is-eq (get status claim) CLAIM-PENDING) err-invalid-claim)
      (asserts! (<= stacks-block-height (get review-deadline claim)) err-claim-expired)
      
      (let 
        (
          (new-status (if approve CLAIM-APPROVED CLAIM-REJECTED))
          (payout-amount (if approve 
                          (calculate-payout (get claim-amount claim) payout-percentage)
                          u0))
        )
        ;; Update claim status
        (map-set claims
          { claim-id: claim-id }
          (merge claim {
            status: new-status,
            payout-amount: payout-amount,
            resolution-block: (some stacks-block-height),
            dispute-reason: notes
          })
        )
        
        (ok { approved: approve, payout-amount: payout-amount })
      )
    )
  )
)

;; Process payout for approved claim
(define-public (process-payout (claim-id uint))
  (begin
    (asserts! (claim-exists claim-id) err-not-found)
    
    (let 
      (
        (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-not-found))
      )
      (asserts! (is-eq (get status claim) CLAIM-APPROVED) err-invalid-claim)
      (asserts! (> (get payout-amount claim) u0) err-invalid-amount)
      (asserts! (>= (var-get claims-fund) (get payout-amount claim)) err-insufficient-funds)
      
      ;; Update claim status to paid
      (map-set claims
        { claim-id: claim-id }
        (merge claim { status: CLAIM-PAID })
      )
      
      ;; Update fund and statistics
      (var-set claims-fund (- (var-get claims-fund) (get payout-amount claim)))
      (var-set total-payouts (+ (var-get total-payouts) (get payout-amount claim)))
      
      (ok (get payout-amount claim))
    )
  )
)

;; Dispute a claim decision
(define-public (dispute-claim (claim-id uint) (dispute-reason (string-ascii 200)))
  (begin
    (asserts! (claim-exists claim-id) err-not-found)
    
    (let 
      (
        (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-not-found))
      )
      (asserts! (is-eq (get claimant claim) tx-sender) err-unauthorized)
      (asserts! (or (is-eq (get status claim) CLAIM-REJECTED) 
                    (is-eq (get status claim) CLAIM-APPROVED)) err-invalid-claim)
      
      ;; Record dispute
      (map-set claim-disputes
        { claim-id: claim-id }
        {
          disputer: tx-sender,
          dispute-block: stacks-block-height,
          resolution-status: u0,
          arbitrator: none
        }
      )
      
      ;; Update claim status
      (map-set claims
        { claim-id: claim-id }
        (merge claim { 
          status: CLAIM-DISPUTED,
          dispute-reason: (some dispute-reason)
        })
      )
      
      (ok true)
    )
  )
)

;; Add funds to claims reserve (owner only)
(define-public (add-claims-fund (amount uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> amount u0) err-invalid-amount)
    
    (var-set claims-fund (+ (var-get claims-fund) amount))
    (ok (var-get claims-fund))
  )
)

;; Authorize reviewer (owner only)
(define-public (authorize-reviewer (reviewer principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set authorized-reviewers
      { reviewer: reviewer }
      { active: true, claims-reviewed: u0, approval-rate: u0 }
    )
    (ok true)
  )
)

;; read only functions

;; Get claim details
(define-read-only (get-claim (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

;; Get claims for a policy
(define-read-only (get-policy-claims (policy-id uint))
  (map-get? policy-claims { policy-id: policy-id })
)

;; Get claim reviewer assignment
(define-read-only (get-claim-reviewer (claim-id uint))
  (map-get? claim-reviewers { claim-id: claim-id })
)

;; Check if claim is pending
(define-read-only (is-claim-pending (claim-id uint))
  (match (map-get? claims { claim-id: claim-id })
    claim (is-eq (get status claim) CLAIM-PENDING)
    false
  )
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-claims: (var-get total-claims),
    total-payouts: (var-get total-payouts),
    claims-fund: (var-get claims-fund),
    next-claim-id: (var-get next-claim-id)
  }
)

;; Get dispute information
(define-read-only (get-claim-dispute (claim-id uint))
  (map-get? claim-disputes { claim-id: claim-id })
)

;; Check reviewer authorization status
(define-read-only (get-reviewer-status (reviewer principal))
  (map-get? authorized-reviewers { reviewer: reviewer })
)
