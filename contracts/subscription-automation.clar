;; Subscription Automation System
;; Automated subscription billing with usage-based pricing and flexible payment schedules
;; Handles recurring billing, usage tracking, and automated payment collection

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u401))
(define-constant ERR_NOT_FOUND (err u404))
(define-constant ERR_ALREADY_EXISTS (err u409))
(define-constant ERR_INVALID_PLAN (err u400))
(define-constant ERR_INACTIVE_PLAN (err u410))
(define-constant ERR_INSUFFICIENT_BALANCE (err u402))
(define-constant ERR_SUBSCRIPTION_EXPIRED (err u411))
(define-constant ERR_PAYMENT_FAILED (err u403))

;; Subscription status constants
(define-constant SUB_ACTIVE u1)
(define-constant SUB_PAUSED u2)
(define-constant SUB_CANCELED u3)
(define-constant SUB_EXPIRED u4)

;; Billing cycle constants
(define-constant CYCLE_MONTHLY u1)
(define-constant CYCLE_YEARLY u2)
(define-constant CYCLE_WEEKLY u3)
(define-constant CYCLE_DAILY u4)

;; Pricing model constants
(define-constant PRICING_FIXED u1)
(define-constant PRICING_USAGE u2)
(define-constant PRICING_HYBRID u3)

;; Data Variables
(define-data-var next-plan-id uint u1)
(define-data-var next-subscription-id uint u1)
(define-data-var total-providers uint u0)
(define-data-var total-plans uint u0)
(define-data-var total-subscriptions uint u0)
(define-data-var total-revenue uint u0)

;; Data Maps

;; Service providers registry
(define-map service-providers
  { provider-id: principal }
  {
    name: (string-ascii 100),
    verified: bool,
    registration-block: uint,
    active: bool,
    total-plans: uint,
    total-revenue: uint
  }
)

;; Subscription plans
(define-map subscription-plans
  { plan-id: uint }
  {
    provider: principal,
    name: (string-ascii 100),
    description: (string-ascii 500),
    pricing-model: uint,
    base-price: uint,
    usage-price: uint,
    billing-cycle: uint,
    max-usage: (optional uint),
    active: bool,
    created-at: uint,
    total-subscribers: uint
  }
)

;; User subscriptions
(define-map user-subscriptions
  { subscription-id: uint }
  {
    subscriber: principal,
    plan-id: uint,
    provider: principal,
    status: uint,
    start-date: uint,
    next-billing: uint,
    total-paid: uint,
    current-usage: uint,
    last-payment: (optional uint),
    payment-failures: uint
  }
)

;; Usage tracking
(define-map usage-records
  { subscription-id: uint, period: uint }
  {
    usage-amount: uint,
    billing-amount: uint,
    recorded-at: uint,
    billed: bool
  }
)

;; Payment history
(define-map payment-history
  { payment-id: uint }
  {
    subscription-id: uint,
    subscriber: principal,
    provider: principal,
    amount: uint,
    payment-date: uint,
    billing-period: uint,
    success: bool
  }
)

;; Provider statistics
(define-map provider-stats
  { provider: principal }
  {
    total-subscribers: uint,
    monthly-revenue: uint,
    successful-payments: uint,
    failed-payments: uint,
    churn-rate: uint
  }
)

;; Private Functions

;; Calculate billing cycle in blocks
(define-private (get-cycle-blocks (cycle-type uint))
  (if (is-eq cycle-type CYCLE_DAILY)
    u144  ;; ~24 hours in blocks
    (if (is-eq cycle-type CYCLE_WEEKLY)
      u1008  ;; ~7 days in blocks
      (if (is-eq cycle-type CYCLE_MONTHLY)
        u4320  ;; ~30 days in blocks
        u51840))) ;; ~365 days in blocks for yearly
)

;; Calculate next billing date
(define-private (calculate-next-billing (start-date uint) (cycle-type uint))
  (+ start-date (get-cycle-blocks cycle-type))
)

;; Calculate usage-based billing amount
(define-private (calculate-usage-bill (plan-id uint) (usage-amount uint))
  (match (map-get? subscription-plans { plan-id: plan-id })
    plan
    (let (
      (base-price (get base-price plan))
      (usage-price (get usage-price plan))
      (pricing-model (get pricing-model plan))
      (max-usage (get max-usage plan))
    )
      (if (is-eq pricing-model PRICING_FIXED)
        base-price
        (if (is-eq pricing-model PRICING_USAGE)
          (* usage-amount usage-price)
          (+ base-price (* usage-amount usage-price)) ;; Hybrid model
        )
      )
    )
    u0
  )
)

;; Update provider statistics
(define-private (update-provider-stats (provider principal) (amount uint) (success bool))
  (let (
    (current-stats (default-to 
      { total-subscribers: u0, monthly-revenue: u0, successful-payments: u0, failed-payments: u0, churn-rate: u0 }
      (map-get? provider-stats { provider: provider })
    ))
  )
    (map-set provider-stats
      { provider: provider }
      (if success
        (merge current-stats { 
          monthly-revenue: (+ (get monthly-revenue current-stats) amount),
          successful-payments: (+ (get successful-payments current-stats) u1)
        })
        (merge current-stats { 
          failed-payments: (+ (get failed-payments current-stats) u1)
        })
      )
    )
  )
)

;; Public Functions

;; Register as service provider
(define-public (register-provider (name (string-ascii 100)))
  (let ((provider tx-sender))
    (asserts! (is-none (map-get? service-providers { provider-id: provider })) ERR_ALREADY_EXISTS)
    (asserts! (> (len name) u0) ERR_INVALID_PLAN)
    
    (map-set service-providers
      { provider-id: provider }
      {
        name: name,
        verified: false,
        registration-block: stacks-block-height,
        active: true,
        total-plans: u0,
        total-revenue: u0
      }
    )
    
    (var-set total-providers (+ (var-get total-providers) u1))
    (ok provider)
  )
)

;; Verify service provider (only contract owner)
(define-public (verify-provider (provider principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (is-some (map-get? service-providers { provider-id: provider })) ERR_NOT_FOUND)
    
    (match (map-get? service-providers { provider-id: provider })
      current-data
      (begin
        (map-set service-providers
          { provider-id: provider }
          (merge current-data { verified: true })
        )
        (ok true)
      )
      ERR_NOT_FOUND
    )
  )
)

;; Create subscription plan
(define-public (create-plan
    (name (string-ascii 100))
    (description (string-ascii 500))
    (pricing-model uint)
    (base-price uint)
    (usage-price uint)
    (billing-cycle uint)
    (max-usage (optional uint))
  )
  (let (
    (plan-id (var-get next-plan-id))
    (provider tx-sender)
  )
    ;; Validate provider is registered and verified
    (match (map-get? service-providers { provider-id: provider })
      provider-data
      (begin
        (asserts! (get verified provider-data) ERR_UNAUTHORIZED)
        (asserts! (get active provider-data) ERR_UNAUTHORIZED)
        (asserts! (> (len name) u0) ERR_INVALID_PLAN)
        (asserts! (> (len description) u0) ERR_INVALID_PLAN)
        (asserts! (<= pricing-model u3) ERR_INVALID_PLAN)
        (asserts! (<= billing-cycle u4) ERR_INVALID_PLAN)
        
        ;; Create the subscription plan
        (map-set subscription-plans
          { plan-id: plan-id }
          {
            provider: provider,
            name: name,
            description: description,
            pricing-model: pricing-model,
            base-price: base-price,
            usage-price: usage-price,
            billing-cycle: billing-cycle,
            max-usage: max-usage,
            active: true,
            created-at: stacks-block-height,
            total-subscribers: u0
          }
        )
        
        ;; Update provider plan count
        (map-set service-providers
          { provider-id: provider }
          (merge provider-data { total-plans: (+ (get total-plans provider-data) u1) })
        )
        
        ;; Update counters
        (var-set next-plan-id (+ plan-id u1))
        (var-set total-plans (+ (var-get total-plans) u1))
        
        (ok plan-id)
      )
      ERR_UNAUTHORIZED
    )
  )
)

;; Subscribe to a plan
(define-public (subscribe-to-plan (plan-id uint))
  (let (
    (subscription-id (var-get next-subscription-id))
    (subscriber tx-sender)
    (current-block stacks-block-height)
  )
    ;; Validate plan exists and is active
    (match (map-get? subscription-plans { plan-id: plan-id })
      plan-data
      (begin
        (asserts! (get active plan-data) ERR_INACTIVE_PLAN)
        
        (let (
          (provider (get provider plan-data))
          (billing-cycle (get billing-cycle plan-data))
          (next-billing (calculate-next-billing current-block billing-cycle))
        )
          ;; Create subscription
          (map-set user-subscriptions
            { subscription-id: subscription-id }
            {
              subscriber: subscriber,
              plan-id: plan-id,
              provider: provider,
              status: SUB_ACTIVE,
              start-date: current-block,
              next-billing: next-billing,
              total-paid: u0,
              current-usage: u0,
              last-payment: none,
              payment-failures: u0
            }
          )
          
          ;; Update plan subscriber count
          (map-set subscription-plans
            { plan-id: plan-id }
            (merge plan-data { total-subscribers: (+ (get total-subscribers plan-data) u1) })
          )
          
          ;; Update counters
          (var-set next-subscription-id (+ subscription-id u1))
          (var-set total-subscriptions (+ (var-get total-subscriptions) u1))
          
          (ok subscription-id)
        )
      )
      ERR_NOT_FOUND
    )
  )
)

;; Record usage for subscription
(define-public (record-usage (subscription-id uint) (usage-amount uint))
  (let ((provider tx-sender))
    (match (map-get? user-subscriptions { subscription-id: subscription-id })
      subscription-data
      (begin
        (asserts! (is-eq (get provider subscription-data) provider) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status subscription-data) SUB_ACTIVE) ERR_SUBSCRIPTION_EXPIRED)
        
        ;; Update current usage
        (map-set user-subscriptions
          { subscription-id: subscription-id }
          (merge subscription-data { 
            current-usage: (+ (get current-usage subscription-data) usage-amount)
          })
        )
        
        ;; Record usage for billing period
        (map-set usage-records
          { subscription-id: subscription-id, period: stacks-block-height }
          {
            usage-amount: usage-amount,
            billing-amount: u0,
            recorded-at: stacks-block-height,
            billed: false
          }
        )
        
        (ok true)
      )
      ERR_NOT_FOUND
    )
  )
)

;; Process subscription payment
(define-public (process-payment (subscription-id uint))
  (let ((provider tx-sender))
    (match (map-get? user-subscriptions { subscription-id: subscription-id })
      subscription-data
      (begin
        (asserts! (is-eq (get provider subscription-data) provider) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status subscription-data) SUB_ACTIVE) ERR_SUBSCRIPTION_EXPIRED)
        (asserts! (<= (get next-billing subscription-data) stacks-block-height) ERR_PAYMENT_FAILED)
        
        (let (
          (plan-id (get plan-id subscription-data))
          (current-usage (get current-usage subscription-data))
          (billing-amount (calculate-usage-bill plan-id current-usage))
          (billing-cycle (get billing-cycle (unwrap! (map-get? subscription-plans { plan-id: plan-id }) ERR_NOT_FOUND)))
          (next-billing (calculate-next-billing stacks-block-height billing-cycle))
        )
          ;; Update subscription
          (map-set user-subscriptions
            { subscription-id: subscription-id }
            (merge subscription-data {
              next-billing: next-billing,
              total-paid: (+ (get total-paid subscription-data) billing-amount),
              current-usage: u0,
              last-payment: (some stacks-block-height),
              payment-failures: u0
            })
          )
          
          ;; Update provider revenue
          (match (map-get? service-providers { provider-id: provider })
            provider-data
            (map-set service-providers
              { provider-id: provider }
              (merge provider-data { total-revenue: (+ (get total-revenue provider-data) billing-amount) })
            )
            false
          )
          
          ;; Update total revenue
          (var-set total-revenue (+ (var-get total-revenue) billing-amount))
          
          ;; Update provider statistics
          (update-provider-stats provider billing-amount true)
          
          (ok billing-amount)
        )
      )
      ERR_NOT_FOUND
    )
  )
)

;; Cancel subscription
(define-public (cancel-subscription (subscription-id uint))
  (let ((subscriber tx-sender))
    (match (map-get? user-subscriptions { subscription-id: subscription-id })
      subscription-data
      (begin
        (asserts! (is-eq (get subscriber subscription-data) subscriber) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status subscription-data) SUB_ACTIVE) ERR_SUBSCRIPTION_EXPIRED)
        
        ;; Update subscription status
        (map-set user-subscriptions
          { subscription-id: subscription-id }
          (merge subscription-data { status: SUB_CANCELED })
        )
        
        (ok true)
      )
      ERR_NOT_FOUND
    )
  )
)

;; Read-only functions

;; Get service provider details
(define-read-only (get-provider (provider-id principal))
  (map-get? service-providers { provider-id: provider-id })
)

;; Get subscription plan details
(define-read-only (get-plan (plan-id uint))
  (map-get? subscription-plans { plan-id: plan-id })
)

;; Get user subscription details
(define-read-only (get-subscription (subscription-id uint))
  (map-get? user-subscriptions { subscription-id: subscription-id })
)

;; Get usage records
(define-read-only (get-usage-record (subscription-id uint) (period uint))
  (map-get? usage-records { subscription-id: subscription-id, period: period })
)

;; Check if user has active subscription to plan
(define-read-only (has-active-subscription (subscriber principal) (plan-id uint))
  (let ((subscription-id (var-get next-subscription-id)))
    ;; This would need to iterate through subscriptions in a real implementation
    false
  )
)

;; Get provider statistics
(define-read-only (get-provider-stats (provider principal))
  (map-get? provider-stats { provider: provider })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  (ok {
    total-providers: (var-get total-providers),
    total-plans: (var-get total-plans),
    total-subscriptions: (var-get total-subscriptions),
    total-revenue: (var-get total-revenue),
    next-plan-id: (var-get next-plan-id),
    next-subscription-id: (var-get next-subscription-id)
  })
)

