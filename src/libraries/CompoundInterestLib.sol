// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/utils/math/Math.sol";

struct InterestConfig {
    uint16 interestRateBps; // this is the NET interest rate, not including protocol fees
    uint16 numberOfPeriodsPerYear;
}

struct InterestComputationState {
    uint256 accruedInterest; // interest accrued and not yet paid
    // The last period that `accruedInterest` covers, counted from the interest start.
    // Compound interest: a compounding period. Simple interest: a complete day.
    uint256 latestPeriodNumber;
    uint16 protocolFeeBps;
    uint256 totalGrossInterestPaid;
}

uint16 constant MAX_DAYS_PER_YEAR = 365;
uint256 constant SECONDS_PER_YEAR = 31536000;
uint16 constant MAX_BPS = 10_000;
uint256 constant ONE = 10 ** 18;

library CompoundInterestLib {
    error InvalidPeriodsPerYear();

    /**
     * @notice Validates interest configuration
     * @param config The interest configuration to validate
     */
    function validateInterestConfig(InterestConfig memory config) public pure {
        // Skip validation if interest is disabled
        if (config.interestRateBps == 0) {
            return;
        }

        // Allow numberOfPeriodsPerYear to be 0 (simple interest) or up to MAX_DAYS_PER_YEAR
        if (config.numberOfPeriodsPerYear > MAX_DAYS_PER_YEAR) {
            revert InvalidPeriodsPerYear();
        }
    }

    /**
     * @notice Computes the interest for a given principal, dueBy date, and interest configuration
     * @dev An implication is made that if remainingPrincipal is 0, there cannot be any interest accrued
     * @dev The protocolFeeBps is added to the interestRateBps to get the gross interest rate
     * @dev When numberOfPeriodsPerYear is 0, simple interest is calculated (no compounding)
     * @param state The current interest computation state
     * @param remainingPrincipal The remaining principal to compute interest for
     * @param interestStartTimestamp The interest start timestamp
     * @param config The interest configuration
     */
    function computeInterest(
        uint256 remainingPrincipal,
        uint256 interestStartTimestamp,
        InterestConfig memory config,
        InterestComputationState memory state
    ) public view returns (InterestComputationState memory) {
        uint256 currentTimestamp = block.timestamp;

        if (
            config.interestRateBps == 0 || config.numberOfPeriodsPerYear > MAX_DAYS_PER_YEAR
                || interestStartTimestamp == 0 || interestStartTimestamp >= currentTimestamp || remainingPrincipal == 0
        ) {
            return state;
        }

        // Handle simple interest case (numberOfPeriodsPerYear == 0)
        if (config.numberOfPeriodsPerYear == 0) {
            return _computeSimpleInterest(remainingPrincipal, interestStartTimestamp, config, state, currentTimestamp);
        }

        uint256 numberOfPeriodsPerYear = uint256(config.numberOfPeriodsPerYear);

        // Calculate the number of periods since the interest start timestamp
        uint256 secondsPerPeriod = SECONDS_PER_YEAR / numberOfPeriodsPerYear;
        uint256 currentPeriodNumber = currentTimestamp > interestStartTimestamp
            ? (currentTimestamp - interestStartTimestamp) / secondsPerPeriod
            : 0;

        uint256 periodsElapsed =
            currentPeriodNumber > state.latestPeriodNumber ? currentPeriodNumber - state.latestPeriodNumber : 0;
        // If no complete period has elapsed, return the previously accrued interest
        if (periodsElapsed == 0) {
            return state;
        }

        // Calculate interest rate per period scaled to 18 decimal places
        uint256 ratePerPeriodScaled =
            Math.mulDiv(uint256(config.interestRateBps + state.protocolFeeBps), ONE, numberOfPeriodsPerYear * MAX_BPS);

        // Calculate compound factor: (1 + r)^n
        // Using the formula: x^n = exp(n * ln(x))
        uint256 compoundFactor = _calculateCompoundFactor(ONE + ratePerPeriodScaled, periodsElapsed);

        // Apply compound factor to current total amount
        uint256 totalWithInterest = Math.mulDiv(remainingPrincipal + state.accruedInterest, compoundFactor, ONE);

        // remove the principal from the total amount to get the current total accrued interest
        uint256 totalAccruedInterest = totalWithInterest - remainingPrincipal;

        // Add to previously accrued interest
        return InterestComputationState({
            accruedInterest: totalAccruedInterest,
            latestPeriodNumber: currentPeriodNumber,
            protocolFeeBps: state.protocolFeeBps,
            totalGrossInterestPaid: state.totalGrossInterestPaid
        });
    }

    /**
     * @dev Compute simple interest when numberOfPeriodsPerYear is 0 (no compounding)
     * Simple Interest = Principal × Rate × Time (in days)
     * Interest accrues daily, not continuously
     * @dev Only the days since `state.latestPeriodNumber` are added, on top of `state.accruedInterest`.
     * The caller stores the returned state at every payment, so interest that was paid is not charged
     * again and each day accrues on the principal outstanding that day.
     * @param remainingPrincipal The remaining principal to compute interest for
     * @param interestStartTimestamp The interest start date
     * @param config The interest configuration
     * @param state The current interest computation state
     * @param currentTimestamp The current timestamp
     */
    function _computeSimpleInterest(
        uint256 remainingPrincipal,
        uint256 interestStartTimestamp,
        InterestConfig memory config,
        InterestComputationState memory state,
        uint256 currentTimestamp
    ) private pure returns (InterestComputationState memory) {
        // Complete days since the interest start (interest only accrues on complete days)
        uint256 currentDayNumber = (currentTimestamp - interestStartTimestamp) / 1 days;

        // Days that `state.accruedInterest` does not cover yet
        uint256 daysElapsed =
            currentDayNumber > state.latestPeriodNumber ? currentDayNumber - state.latestPeriodNumber : 0;

        // If no complete day has elapsed since the last accrual, return the current state
        if (daysElapsed == 0) {
            return state;
        }

        // Convert days to years (scaled by ONE for precision)
        uint256 yearsElapsedScaled = Math.mulDiv(daysElapsed, ONE, MAX_DAYS_PER_YEAR);

        // Calculate the annual interest rate (including protocol fee)
        uint256 annualRateScaled = Math.mulDiv(uint256(config.interestRateBps + state.protocolFeeBps), ONE, MAX_BPS);

        // Simple interest for the new days only: Principal × Rate × Time
        uint256 newInterest =
            Math.mulDiv(Math.mulDiv(remainingPrincipal, annualRateScaled, ONE), yearsElapsedScaled, ONE);

        return InterestComputationState({
            accruedInterest: state.accruedInterest + newInterest,
            latestPeriodNumber: currentDayNumber,
            protocolFeeBps: state.protocolFeeBps,
            totalGrossInterestPaid: state.totalGrossInterestPaid
        });
    }

    /**
     * @dev Calculate (1 + r)^n using binomial approximation
     * For practical interest rates, this approximation is sufficient
     * For better precision with larger rates, use a more sophisticated algorithm
     */
    function _calculateCompoundFactor(uint256 base, uint256 exponent) private pure returns (uint256 result) {
        result = ONE;

        while (exponent > 0) {
            if (exponent % 2 == 1) {
                result = (result * base) / ONE;
            }
            base = (base * base) / ONE;
            exponent /= 2;
        }

        return result;
    }
}
