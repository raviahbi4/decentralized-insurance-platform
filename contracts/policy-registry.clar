;; policy-registry
;; Smart contract to create and manage insurance policies on the blockchain

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-policy-expired (err u104))
(define-constant err-policy-claimed (err u105))
(define-constant err-insufficient-funds (err u106))

;; Policy status enumeration
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-EXPIRED u2)
(define-constant STATUS-CLAIMED u3)
(define-constant STATUS-CANCELLED u4)

;; data maps and vars
(define-data-var next-policy-id uint u1)

;; Main policy registry map
(define-map policies 
  { policy-id: uint }
  {
    policyholder: principal,
    beneficiary: principal,
    coverage-amount: uint,
    premium-paid: uint,
    creation-block: uint,
    expiry-block: uint,
    status: uint,
    policy-type: (string-ascii 50),
    claim-amount: uint
  }
)

;; Map to track user's active policies
(define-map user-policies
  { user: principal }
  { policy-count: uint, total-coverage: uint }
)

;; Map to track premium payments
(define-map premium-payments
  { policy-id: uint, payment-id: uint }
  { amount: uint, payment-block: uint, status: bool }
)

;; Contract statistics
(define-data-var total-policies uint u0)
(define-data-var total-coverage uint u0)
(define-data-var total-premiums uint u0)

;; private functions

;; Check if policy exists
(define-private (policy-exists (policy-id uint))
  (is-some (map-get? policies { policy-id: policy-id }))
)

;; Get current block height
(define-private (get-current-block)
  stacks-block-height
)

;; Calculate expiry block based on duration in days
(define-private (calculate-expiry-block (duration-days uint))
  (+ stacks-block-height (* duration-days u144)) ;; Assuming ~144 blocks per day
)

;; Validate policy parameters
(define-private (validate-policy-params (coverage-amount uint) (premium uint))
  (and 
    (> coverage-amount u0)
    (> premium u0)
    (<= premium coverage-amount)
  )
)

;; Update user policy statistics
(define-private (update-user-stats (user principal) (coverage-amount uint))
  (let 
    (
      (current-stats (default-to { policy-count: u0, total-coverage: u0 } 
                      (map-get? user-policies { user: user })))
    )
    (map-set user-policies 
      { user: user }
      {
        policy-count: (+ (get policy-count current-stats) u1),
        total-coverage: (+ (get total-coverage current-stats) coverage-amount)
      }
    )
  )
)

;; public functions

;; Create a new insurance policy
(define-public (create-policy 
  (beneficiary principal)
  (coverage-amount uint)
  (premium uint)
  (duration-days uint)
  (policy-type (string-ascii 50))
  )
  (let 
    (
      (policy-id (var-get next-policy-id))
      (expiry-block (calculate-expiry-block duration-days))
    )
    (asserts! (validate-policy-params coverage-amount premium) err-invalid-amount)
    (asserts! (> duration-days u0) err-invalid-amount)
    
    ;; Store the policy
    (map-set policies
      { policy-id: policy-id }
      {
        policyholder: tx-sender,
        beneficiary: beneficiary,
        coverage-amount: coverage-amount,
        premium-paid: premium,
        creation-block: stacks-block-height,
        expiry-block: expiry-block,
        status: STATUS-ACTIVE,
        policy-type: policy-type,
        claim-amount: u0
      }
    )
    
    ;; Update statistics
    (update-user-stats tx-sender coverage-amount)
    (var-set next-policy-id (+ policy-id u1))
    (var-set total-policies (+ (var-get total-policies) u1))
    (var-set total-coverage (+ (var-get total-coverage) coverage-amount))
    (var-set total-premiums (+ (var-get total-premiums) premium))
    
    (ok policy-id)
  )
)

;; Update policy status (owner only)
(define-public (update-policy-status (policy-id uint) (new-status uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (policy-exists policy-id) err-not-found)
    
    (let 
      (
        (policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found))
      )
      (map-set policies
        { policy-id: policy-id }
        (merge policy { status: new-status })
      )
      (ok true)
    )
  )
)

;; Mark policy as claimed
(define-public (mark-policy-claimed (policy-id uint) (claim-amount uint))
  (begin
    (asserts! (policy-exists policy-id) err-not-found)
    
    (let 
      (
        (policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found))
      )
      (asserts! (is-eq (get status policy) STATUS-ACTIVE) err-policy-claimed)
      (asserts! (<= claim-amount (get coverage-amount policy)) err-invalid-amount)
      
      (map-set policies
        { policy-id: policy-id }
        (merge policy { 
          status: STATUS-CLAIMED,
          claim-amount: claim-amount
        })
      )
      (ok true)
    )
  )
)

;; Cancel policy (policyholder only)
(define-public (cancel-policy (policy-id uint))
  (begin
    (asserts! (policy-exists policy-id) err-not-found)
    
    (let 
      (
        (policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found))
      )
      (asserts! (is-eq (get policyholder policy) tx-sender) err-owner-only)
      (asserts! (is-eq (get status policy) STATUS-ACTIVE) err-policy-claimed)
      
      (map-set policies
        { policy-id: policy-id }
        (merge policy { status: STATUS-CANCELLED })
      )
      (ok true)
    )
  )
)

;; Read-only functions

;; Get policy details
(define-read-only (get-policy (policy-id uint))
  (map-get? policies { policy-id: policy-id })
)

;; Get user policy statistics
(define-read-only (get-user-stats (user principal))
  (map-get? user-policies { user: user })
)

;; Check if policy is active
(define-read-only (is-policy-active (policy-id uint))
  (match (map-get? policies { policy-id: policy-id })
    policy (and 
            (is-eq (get status policy) STATUS-ACTIVE)
            (< stacks-block-height (get expiry-block policy))
           )
    false
  )
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-policies: (var-get total-policies),
    total-coverage: (var-get total-coverage),
    total-premiums: (var-get total-premiums),
    next-policy-id: (var-get next-policy-id)
  }
)

;; Check if policy has expired
(define-read-only (is-policy-expired (policy-id uint))
  (match (map-get? policies { policy-id: policy-id })
    policy (>= stacks-block-height (get expiry-block policy))
    false
  )
)
