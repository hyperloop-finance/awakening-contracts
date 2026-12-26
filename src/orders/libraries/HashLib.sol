// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2025 Morpho Association
pragma solidity ^0.8.0;

import {Offer, Market, CollateralParams} from "../../interfaces/IAwakening.sol";

/// @dev keccak256("CollateralParams(address token,address oracle)").
bytes32 constant COLLATERAL_PARAMS_TYPEHASH = 0x0c4f2c279b10d8346c4943fffb51f100eab965e879d825d0f6ee977f53052237;
/// @dev keccak256(bytes.concat(MARKET_TYPE, COLLATERAL_PARAMS_TYPE)).
bytes32 constant MARKET_TYPEHASH = 0xd20ff88e618f8d7b28c077e547d16b643d52cecbf8c5377b6ed3efbb986b0dfc;
/// @dev keccak256(bytes.concat(OFFER_TYPE, COLLATERAL_PARAMS_TYPE, MARKET_TYPE)).
bytes32 constant OFFER_TYPEHASH = 0xda3f3e57e3e869f44e8b5a859c5c8b5f3e2330188d9022aa8128bb52aff22ced;

library HashLib {
    error LeafIndexOutOfRange();
    error TreeTooHigh();

    /// @dev Returns the EIP-712 typehash of OfferTree(Offer[2]...[2] offerTree) with height levels.
    /// @dev Same as keccak256(bytes.concat("OfferTree(Offer[2]...[2] offerTree)", COLLATERAL_PARAMS_TYPE,
    /// MARKET_TYPE, OFFER_TYPE)).
    /// @dev Reverts if height is greater than 20.
    function offerTreeTypeHash(uint256 height) internal pure returns (bytes32) {
        if (height <= 10) {
            if (height == 0) return 0x4f14ce515d2619f76e6e8c8cf8b11368e1dd79d27ae2526f70fa6d61297c11fb;
            if (height == 1) return 0x2c5985ff80052d4d61e1601b6f58fb1b9944b4598ae2d28c132bee733f322ef4;
            if (height == 2) return 0x62ffb48ac36575ed9c3772fb7df9cfa92eef21edcfbd2b9a9da5221bba14a705;
            if (height == 3) return 0x7cb02f220e5bb2687654b48d34fe0b411a542f61b736b36dc3eb272678f177f3;
            if (height == 4) return 0xf365bd634d29b03e0a37a949d9ab0b3d585256a24526ba278d0df8d5ddf0aa82;
            if (height == 5) return 0x2a071de8bae76c7fece2fc6b6f9a6e51ca5619be2528412a98ba2f06012bae5c;
            if (height == 6) return 0x4ec354703fee33b16fad2233f89525bc8ce3745a1b5a38a6945145b70c879655;
            if (height == 7) return 0x5e2a01fdf9ffa3c74fb49dcdb6ca6498228692fd4db9a661aca5aaa16b370255;
            if (height == 8) return 0x67724d1c99e852a908e7277a2ab7ce276c3fe419d6353b90fbdf1ea556c17702;
            if (height == 9) return 0xb1a4c20e61904ccbe90c638a8dde0f3f7cdc69f6c0ddba271d2ad90d631a5a82;
            return 0xbcb391e5f4b79df0b036c62ffa34fe0501da82cf6c3537968fd774356ed412f6;
        } else {
            if (height == 11) return 0x835f1df18f48323ac5e295091e9c1b542e109c8fbc19eec0eff0d98f5169df75;
            if (height == 12) return 0xa642486705f65f44cefc2537337a586fcd13b8aa86bd72b85637ddb55dc196fd;
            if (height == 13) return 0x9cdcbfd43cd176f02d74d3d9491e879e15a2aa7a0b00ada396cbb2382345ddff;
            if (height == 14) return 0x5b3d11de7e3164a02d60b4dc35b6ea086c7416dfadd079733b43734410744878;
            if (height == 15) return 0x13eb0c318cc6a7e05ad02991a2741658e263eb9081bc6cf61c84f6aa5a51edc0;
            if (height == 16) return 0x4966ac2d373f56c6d5b1738b7a032c241868a96de8bfe33cf40e55e52af546bf;
            if (height == 17) return 0x23735d5c39f36f895f1ba0a8287eec6a40af8f8d3bb68bee05f8eade1033d3c4;
            if (height == 18) return 0xb7a6194c6cc52e871c17a16dd03b439c278ec813eacc518e87ba7f552ca2c312;
            if (height == 19) return 0xb03e9f71f48e261159bcaed0f4f5bfced4896bfc7f61cc33805936166a1d2f94;
            if (height == 20) return 0xcb4cc777300392d2053b547974424f12db2ecfe82d82eea54dda969fa56a530f;
            revert TreeTooHigh();
        }
    }

    /// @dev Verifies a Merkle proof using the leaf index to determine the left/right position of each sibling.
    /// @dev Works for offer-tree heights up to 256, the bit-width of leafIndex.
    function isLeaf(bytes32 root, bytes32 leafHash, uint256 leafIndex, bytes32[] memory proof)
        internal
        pure
        returns (bool)
    {
        require(leafIndex >> proof.length == 0, LeafIndexOutOfRange());
        bytes32 currentHash = leafHash;
        for (uint256 i = 0; i < proof.length; i++) {
            currentHash = (leafIndex >> i) & 1 == 0 ? hashNode(currentHash, proof[i]) : hashNode(proof[i], currentHash);
        }
        return currentHash == root;
    }

    /// @dev Returns the keccak256 hash of the concatenation of left and right.
    function hashNode(bytes32 left, bytes32 right) internal pure returns (bytes32 value) {
        assembly ("memory-safe") {
            mstore(0x00, left)
            mstore(0x20, right)
            value := keccak256(0x00, 0x40)
        }
    }

    /// @dev Computes the EIP-712 hash struct of a CollateralParams.
    function hashCollateralParams(CollateralParams memory collateralParams) internal pure returns (bytes32) {
        return keccak256(abi.encode(COLLATERAL_PARAMS_TYPEHASH, collateralParams.token, collateralParams.oracle));
    }

    /// @dev Computes the EIP-712 hash struct of a Market.
    function hashMarket(Market memory market) internal pure returns (bytes32) {
        bytes32[] memory collateralParamsHashes = new bytes32[](market.collateralParams.length);
        for (uint256 i = 0; i < market.collateralParams.length; i++) {
            collateralParamsHashes[i] = hashCollateralParams(market.collateralParams[i]);
        }

        bytes32 collateralParamsHash;
        // same as keccak256(abi.encodePacked(collateralParamsHashes));
        assembly ("memory-safe") {
            collateralParamsHash := keccak256(
                add(collateralParamsHashes, 0x20),
                mul(mload(collateralParamsHashes), 0x20)
            )
        }

        return keccak256(
            abi.encode(
                MARKET_TYPEHASH,
                market.loanToken,
                collateralParamsHash,
                market.maturity,
                market.maxStrike,
                market.penaltyPct,
                market.enterGate
            )
        );
    }

    /// @dev Computes the EIP-712 hash struct of an Offer.
    function hashOffer(Offer memory offer) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                OFFER_TYPEHASH,
                hashMarket(offer.market),
                offer.buy,
                offer.maker,
                offer.start,
                offer.expiry,
                offer.tick,
                offer.group,
                offer.callback,
                keccak256(offer.callbackData),
                offer.receiverIfMakerIsSeller,
                offer.ratifier,
                offer.reduceOnly,
                offer.maxUnits,
                offer.maxAssets,
                offer.maxCollateral,
                offer.maxLtv
            )
        );
    }
}
